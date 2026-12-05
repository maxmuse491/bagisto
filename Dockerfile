# ===========================================================================
# Bagisto — production image for Render (Docker runtime)
#
# One container: Apache + mod_php serving public/, listening on Render's
# $PORT. The database is external (MySQL/MariaDB or PostgreSQL) and every
# setting comes from environment variables set in the Render dashboard.
# No .env file is baked in; see entrypoint.sh for what runs on each boot.
#
#   docker build -t bagisto .
#   docker run -p 10000:10000 -e APP_KEY=... -e DB_HOST=... bagisto
# ===========================================================================

FROM php:8.4-apache-bookworm

ENV COMPOSER_ALLOW_SUPERUSER=1 \
    COMPOSER_NO_INTERACTION=1 \
    PORT=10000 \
    APP_ENV=production \
    APP_DEBUG=false \
    LOG_CHANNEL=stderr \
    QUEUE_CONNECTION=sync \
    SESSION_DRIVER=database \
    CACHE_STORE=database \
    FILESYSTEM_DISK=public \
    BROADCAST_CONNECTION=null

# ---------------------------------------------------------------------------
# System packages + PHP extensions
# ---------------------------------------------------------------------------
RUN apt-get update \
    && apt-get install -y --no-install-recommends git unzip ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY --from=mlocati/php-extension-installer:2 /usr/bin/install-php-extensions /usr/local/bin/

RUN install-php-extensions \
        bcmath \
        calendar \
        exif \
        gd \
        gmp \
        intl \
        opcache \
        pcntl \
        pdo_mysql \
        pdo_pgsql \
        sockets \
        zip

COPY --from=composer:2 /usr/bin/composer /usr/local/bin/composer

# ---------------------------------------------------------------------------
# PHP configuration
# ---------------------------------------------------------------------------
RUN cp "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
    && { \
        echo 'memory_limit=512M'; \
        echo 'upload_max_filesize=64M'; \
        echo 'post_max_size=64M'; \
        echo 'max_execution_time=120'; \
        echo 'expose_php=Off'; \
        echo 'opcache.enable=1'; \
        echo 'opcache.memory_consumption=192'; \
        echo 'opcache.max_accelerated_files=30000'; \
        echo 'opcache.validate_timestamps=0'; \
    } > "$PHP_INI_DIR/conf.d/99-bagisto.ini"

# ---------------------------------------------------------------------------
# Apache: serve public/, honour .htaccess, listen on ${PORT}
#
# Apache expands ${PORT} from the environment at start-up, so Render's
# PORT is picked up without rewriting the config on every boot.
# ---------------------------------------------------------------------------
RUN a2enmod rewrite headers \
    && sed -ri 's!DocumentRoot /var/www/html!DocumentRoot /var/www/html/public!' /etc/apache2/sites-available/000-default.conf \
    && sed -ri 's!<VirtualHost \*:80>!<VirtualHost *:${PORT}>!' /etc/apache2/sites-available/000-default.conf \
    && sed -ri 's!^Listen 80$!Listen ${PORT}!' /etc/apache2/ports.conf \
    && sed -ri '/<Directory \/var\/www\/>/,/<\/Directory>/ s/AllowOverride None/AllowOverride All/' /etc/apache2/apache2.conf \
    && echo 'ServerName localhost' > /etc/apache2/conf-available/servername.conf \
    && echo 'ServerTokens Prod' >> /etc/apache2/conf-available/servername.conf \
    && echo 'ServerSignature Off' >> /etc/apache2/conf-available/servername.conf \
    && a2enconf servername

# ---------------------------------------------------------------------------
# Composer dependencies
#
# packages/ is copied first because composer.json loads it as path
# repositories; doing this before the rest of the source keeps the vendor
# layer cached when only app code changes.
# ---------------------------------------------------------------------------
WORKDIR /var/www/html

COPY composer.json composer.lock ./
COPY packages ./packages

RUN composer install \
        --no-dev \
        --prefer-dist \
        --no-scripts \
        --no-autoloader \
        --no-progress \
    && rm -rf /root/.composer/cache

# ---------------------------------------------------------------------------
# Application source
#
# Compiled front-end assets (public/build, public/themes) are committed to
# the repository, so no Node build step is needed.
# ---------------------------------------------------------------------------
COPY . .

# No artisan in this step: the API Platform provider reads the database
# schema when the app boots, and there is no database at build time.
# Package discovery and storage:link run in entrypoint.sh instead.
RUN : > .env \
    && mkdir -p \
        storage/app/public \
        storage/framework/cache/data \
        storage/framework/sessions \
        storage/framework/views \
        storage/logs \
        bootstrap/cache \
    && rm -f bootstrap/cache/*.php public/storage \
    && composer dump-autoload --optimize --no-dev --no-scripts \
    && mkdir -p public/vendor/bagisto-api public/themes/admin/default/assets \
    && cp -r vendor/api-platform/laravel/public public/vendor/api-platform \
    && cp -r vendor/bagisto/bagisto-api/src/Resources/assets/. public/themes/admin/default/assets/ \
    && cp -r vendor/bagisto/bagisto-api/src/Resources/assets/css \
             vendor/bagisto/bagisto-api/src/Resources/assets/js \
             vendor/bagisto/bagisto-api/src/Resources/assets/images \
             public/vendor/bagisto-api/ \
    && chown -R www-data:www-data storage bootstrap/cache \
    && chmod -R ug+rwX storage bootstrap/cache

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN sed -i 's/\r$//' /usr/local/bin/entrypoint.sh docker/render/setup.php \
    && chmod +x /usr/local/bin/entrypoint.sh

EXPOSE 10000

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["apache2-foreground"]
