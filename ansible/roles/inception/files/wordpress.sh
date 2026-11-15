#!/bin/sh
# Idempotent WordPress bootstrap, run inside the wp-cli container.
# Prints "CHANGED" when it modified something (used by Ansible).

set -eu
cd /var/www/html

log() { printf '[wordpress.sh] %s\n' "$*"; }

# 1. Wait for the wordpress container to copy the core files and wp-config.php
#    (the database is already healthy: compose depends_on)
i=0
until [ -f wp-config.php ] && [ -f wp-includes/version.php ]; do
	i=$((i + 1))
	[ "$i" -gt 60 ] && { log "wp-config.php not found"; exit 1; }
	sleep 2
done

# 2. Install WordPress (only the first time)
if ! wp core is-installed >/dev/null 2>&1; then
	wp core install \
		--url="$WP_URL" \
		--title="$WP_TITLE" \
		--admin_user="$WP_ADMIN_USER" \
		--admin_password="$WP_ADMIN_PASSWORD" \
		--admin_email="$WP_ADMIN_EMAIL" \
		--skip-email
	wp rewrite structure '/%postname%/'
	log "WordPress installed"
	echo CHANGED
fi

# 3. Keep the site URL in sync with the inventory (domain change, new IP...)
if [ "$(wp option get siteurl)" != "$WP_URL" ]; then
	wp option update siteurl "$WP_URL"
	wp option update home "$WP_URL"
	log "Site URL set to $WP_URL"
	echo CHANGED
fi

# 4. Second (non-admin) user
if ! wp user get "$WP_USER" --field=ID >/dev/null 2>&1; then
	wp user create "$WP_USER" "$WP_USER_EMAIL" \
		--role=author \
		--user_pass="$WP_USER_PASSWORD"
	log "User $WP_USER created"
	echo CHANGED
fi

log "done"
