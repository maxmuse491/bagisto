#!/usr/bin/env bash
# ===========================================================================
# entrypoint.sh — runs on every container start on Render, then hands off
# to Apache.
#
#   1. Check required settings (APP_KEY).
#   2. Wait for the external database.
#   3. php artisan migrate --force          (only applies new migrations)
#   4. First boot only: seed + create admin (skipped once data exists)
#   5. Rebuild the config/route/view caches from the current environment.
#
# Nothing here drops tables or reinstalls, so restarts and redeploys are
# safe. Set RUN_MIGRATIONS=false to skip steps 3-4 entirely.
# ===========================================================================
set -euo pipefail

APP_DIR=/var/www/html
cd "$APP_DIR"

log() {
    echo "[entrypoint] $(date -u '+%Y-%m-%d %H:%M:%S') $*"
}

fix_permissions() {
    # Artisan runs as root here; Apache runs as www-data and must be able to
    # write the logs and caches those commands create.
    chown -R www-data:www-data storage bootstrap/cache .env 2>/dev/null || true
}

export PORT="${PORT:-10000}"

# ---------------------------------------------------------------------------
# 1. Required settings
# ---------------------------------------------------------------------------
if [ -z "${APP_KEY:-}" ]; then
    log "ERROR: APP_KEY is not set. Generate one locally with 'php artisan key:generate --show' and add it to the Render environment."
    exit 1
fi

if [ -z "${DB_URL:-}" ] && [ -z "${DB_HOST:-}" ]; then
    log "ERROR: no database configured. Set DB_CONNECTION, DB_HOST, DB_PORT, DB_DATABASE, DB_USERNAME, DB_PASSWORD (or DB_URL)."
    exit 1
fi

# Bagisto's installer middleware looks for a .env file before it trusts the
# database; an empty one is enough, real settings come from the environment.
[ -f .env ] || : > .env

# Caches from an earlier boot may hold stale settings.
php artisan optimize:clear --no-interaction >/dev/null 2>&1 || true

log "Database: ${DB_CONNECTION:-mysql} at ${DB_HOST:-<DB_URL>}:${DB_PORT:-default}"

# ---------------------------------------------------------------------------
# 2. Wait for the database
# ---------------------------------------------------------------------------
DB_WAIT_SECONDS="${DB_WAIT_SECONDS:-60}"

for i in $(seq 1 "$DB_WAIT_SECONDS"); do
    if php docker/render/setup.php ping 2>/dev/null; then
        log "Database is reachable."
        break
    fi

    if [ "$i" -eq "$DB_WAIT_SECONDS" ]; then
        log "ERROR: database not reachable after ${DB_WAIT_SECONDS}s. Last error:"
        php docker/render/setup.php ping || true
        exit 1
    fi

    sleep 1
done

# ---------------------------------------------------------------------------
# 3-4. Migrate, then first-time setup
# ---------------------------------------------------------------------------
if [ "${RUN_MIGRATIONS:-true}" = "true" ]; then
    log "Running migrations..."
    php artisan migrate --force --no-interaction

    log "Checking first-time setup..."
    php docker/render/setup.php install
else
    log "RUN_MIGRATIONS=false: skipping migrations and setup."
fi

# public/storage -> storage/app/public (also made at build time; --force
# keeps it correct if a Render Disk is mounted over storage/app/public).
log "Linking storage..."
php artisan storage:link --force --no-interaction || log "WARNING: storage:link failed."

# ---------------------------------------------------------------------------
# 5. Production caches
# ---------------------------------------------------------------------------
log "Caching config, routes and views..."
if ! php artisan optimize --no-interaction; then
    log "WARNING: 'artisan optimize' failed; continuing without caches."
    php artisan optimize:clear --no-interaction >/dev/null 2>&1 || true
fi

fix_permissions

log "Starting Apache on port ${PORT}..."
exec "$@"
