<?php

/**
 * Boot-time helper for the Render image, called from entrypoint.sh.
 *
 *   php docker/render/setup.php ping     Exit 0 once the database accepts connections.
 *   php docker/render/setup.php install  Seed an empty database and create the first admin.
 *
 * `install` is safe to run on every boot: it never drops or wipes anything,
 * seeds only when the channels table is empty, and creates the admin only
 * when the admins table is empty. Schema changes are left to
 * `php artisan migrate --force`, which entrypoint.sh runs first.
 */

use Illuminate\Contracts\Console\Kernel;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;
use Webkul\Installer\Helpers\DatabaseManager;

$base = dirname(__DIR__, 2);

require $base.'/vendor/autoload.php';

$app = require $base.'/bootstrap/app.php';

$app->make(Kernel::class)->bootstrap();

function out(string $message): void
{
    fwrite(STDOUT, '[setup] '.$message.PHP_EOL);
}

function fail(string $message): never
{
    fwrite(STDERR, '[setup] ERROR: '.$message.PHP_EOL);

    exit(1);
}

function envValue(string $key, ?string $default = null): ?string
{
    $value = getenv($key);

    return ($value === false || $value === '') ? $default : $value;
}

function envList(string $key, string $fallback): array
{
    $value = envValue($key);

    if ($value === null) {
        return [$fallback];
    }

    return array_values(array_filter(array_map('trim', explode(',', $value))));
}

$command = $argv[1] ?? '';

if ($command === 'ping') {
    try {
        DB::connection()->getPdo();

        exit(0);
    } catch (Throwable $e) {
        // PDO messages carry host and driver errors, never the password.
        fwrite(STDERR, '[setup] database not reachable yet: '.$e->getMessage().PHP_EOL);

        exit(1);
    }
}

if ($command !== 'install') {
    fail('usage: php docker/render/setup.php ping|install');
}

if (! Schema::hasTable('channels') || ! Schema::hasTable('admins')) {
    fail('the Bagisto tables are missing; run `php artisan migrate --force` first.');
}

$databaseManager = app(DatabaseManager::class);

$locale = envValue('APP_LOCALE', 'en');
$currency = envValue('APP_CURRENCY', 'USD');

$seedConfig = [
    'default_locale'      => $locale,
    'allowed_locales'     => envList('APP_ALLOWED_LOCALES', $locale),
    'default_currency'    => $currency,
    'allowed_currencies'  => envList('APP_ALLOWED_CURRENCIES', $currency),
    'skip_admin_creation' => true,
];

$freshDatabase = DB::table('channels')->count() === 0;

if ($freshDatabase) {
    out("Empty database: seeding Bagisto's basic data (locale {$locale}, currency {$currency})...");

    if (! $databaseManager->seed($seedConfig)) {
        fail('seeding failed; see the log above.');
    }

    out('Basic data seeded.');
}

if (DB::table('admins')->count() === 0) {
    $password = envValue('ADMIN_PASSWORD');

    if ($password === null || strlen($password) < 6) {
        fail('no admin user exists yet. Set ADMIN_PASSWORD (6+ characters) and, optionally, ADMIN_EMAIL and ADMIN_NAME, then redeploy.');
    }

    $email = envValue('ADMIN_EMAIL', DatabaseManager::DEFAULT_ADMIN_EMAIL);

    if (! $databaseManager->createAdminUser([
        'name'     => envValue('ADMIN_NAME', DatabaseManager::DEFAULT_ADMIN_NAME),
        'email'    => $email,
        'password' => $password,
    ])) {
        fail('creating the admin user failed; see the log above.');
    }

    out("Admin user created: {$email}");
}

if ($freshDatabase && filter_var(envValue('BAGISTO_DEMO_SAMPLES', 'false'), FILTER_VALIDATE_BOOL)) {
    out('Seeding demo products...');

    if (! $databaseManager->seedSampleProducts($seedConfig)) {
        fail('seeding demo products failed; see the log above.');
    }
}

out($freshDatabase ? 'First-time setup complete.' : 'Database already set up; nothing to seed.');

exit(0);
