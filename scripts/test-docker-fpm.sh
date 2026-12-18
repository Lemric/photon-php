#!/bin/bash
# Exercise the shipping nginx and FPM configuration against a disposable app.
set -euo pipefail
export PHP_FPM_IMAGE="${1:?FPM image required}" HTTP_PORT=0
version="${2:?expected PHP version required}"
context="$(cd "$(dirname "$0")/../docker/8.5/photon" && pwd)"
fixture="$(mktemp -d)"
export COMPOSE_PROJECT_NAME="photon-test-$$"
compose=(docker compose -f "$fixture/docker-compose.yml")
cleanup() {
    if [[ $? != 0 ]]; then "${compose[@]}" logs >&2; fi
    "${compose[@]}" down --volumes --rmi local >/dev/null
    rm -rf "$fixture"
}
trap cleanup EXIT
cp -R "$context/docker-compose.yml" "$context/nginx" "$context/html" "$fixture/"
cat > "$fixture/html/probe.php" <<'PHP'
<?php
if (!session_start() || !session_write_close()
    || ini_get('file_uploads') || ini_get('allow_url_fopen')
    || ini_get('display_errors') || function_exists('phpinfo')
    || ini_get('open_basedir') !== '/var/www/html:/var/lib/php-runtime'
    || ini_get('max_execution_time') !== '60') {
    http_response_code(500);
    exit;
}
trigger_error('photon-fpm-log-probe', E_USER_WARNING);
echo PHP_VERSION;
PHP
"${compose[@]}" up --build --wait --wait-timeout 120 -d
url="http://$("${compose[@]}" port nginx 8080)"
curl -fsS -D "$fixture/headers" -o "$fixture/body" "$url/probe.php"
[[ "$(cat "$fixture/body")" == "$version" ]]
grep -Eiq '^Set-Cookie: id=' "$fixture/headers"
for flag in Secure HttpOnly SameSite=Strict; do
    grep -Ei '^Set-Cookie:' "$fixture/headers" | grep -Fqi "$flag"
done
if grep -Eiq '^X-Powered-By:' "$fixture/headers"; then exit 1; fi
[[ "$(curl -sS -o /dev/null -w '%{http_code}' "$url/missing.php")" == 404 ]]
"${compose[@]}" logs php-fpm | grep -F 'photon-fpm-log-probe'
