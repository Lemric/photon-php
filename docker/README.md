# Docker images

PHP 8.5.14 and 8.6.1 container images for **VMware Photon OS 5.x** (`photon:5.0`), built from GPG-signed RPMs published by CI.

## Published images (GHCR)

| Image | Description | Default command |
|-------|-------------|-----------------|
| `ghcr.io/lemric/php85-photon-base` | Core modules + CLI (RPM Requires chain) | `php` |
| `ghcr.io/lemric/php85-photon-cli` | PHP CLI | `php` |
| `ghcr.io/lemric/php85-photon-fpm` | PHP-FPM (+ CLI, required by RPM deps) | `php-fpm -F` |
| `ghcr.io/lemric/php85-photon` | Legacy alias → FPM | `php-fpm -F` |

Nginx (reverse proxy) lives in `docker/8.5/photon/nginx/` — see [Nginx + FPM](#nginx--fpm) below.

Tags: `8.5.14`, `latest`, plus per-arch tags (`8.5.14-x86_64`, …).

## Structure

```
docker/8.5/photon/rpm/
├── Dockerfile            # multi-stage: base, cli, fpm
├── install-php-rpms.sh   # shared RPM install logic
├── repo/                 # populated at CI build time from gh-pages
└── RPM-GPG-KEY-photon-php

docker/8.5/photon/cli/    # legacy: compile from php.net sources
docker/8.5/photon/fpm/    # legacy: compile from php.net sources
```

Production images use **`rpm/`** (native RPM packages, fast CI). The `cli/` and `fpm/` source-compile Dockerfiles remain for local development without a published repo.

Both releases use the RPM Dockerfile under `docker/8.5/photon`. For PHP 8.6,
pass `--build-arg PHP_SERIES=86`, supply the php86 RPMs and tag the result
with `8.6.1`. GHCR uses the corresponding names `php86-photon-base`,
`php86-photon-cli`, `php86-photon-fpm` and `php86-photon`.
Set `PHP_FPM_IMAGE=ghcr.io/lemric/php86-photon-fpm:8.6.1` to select it in Compose.

## PHP security defaults

All runtime targets load `common/99-security.ini`. PHP logs errors to stderr,
hides errors and version headers from clients, disables URL file wrappers and
process execution, and limits memory to 50 MiB per request. FPM limits requests
to 60 seconds, clears inherited environment variables and restricts PHP file
access to the document root and private runtime directories. CLI scripts can
run outside the document root. Install Composer dependencies during the build
in a separate development stage.

Serve production traffic over HTTPS. Session cookies are host-only, Secure,
HttpOnly and SameSite=Strict. They expire after four hours. PHP's session file
garbage collector uses a ten-minute lifetime. Enforce exact idle and absolute
timeouts in the application and rotate the session ID after authentication.

Uploads are disabled by default. To enable them, install a later root-owned
INI file in `/etc/php85/conf.d/` or `/etc/php86/conf.d/`, set `file_uploads=On`
and remove `move_uploaded_file` from the configured disabled-functions list.
The limits are two files and 2 MiB per file. Store accepted files outside the
document root, validate their content and enforce authorization in the application.
For a read-only root filesystem, mount writable storage for the FPM PID in
`/tmp` and the three private subdirectories of `/var/lib/php-runtime`.
Each private directory must be mode 0700 and owned by the runtime UID
(999 for RPM images, 82 for source builds).

The default pool serves `/var/www/html`. Applications with a separate public
directory should set `doc_root` to that directory, allow their required code
paths in the pool's `open_basedir` and match the nginx root and volume mounts.
Add required environment variables with explicit FPM pool `env[NAME]` entries.
The optional Snuffleupagus extension can be added in a derived image after testing its ruleset with the application.

[OWASP PHP Configuration](https://cheatsheetseries.owasp.org/cheatsheets/PHP_Configuration_Cheat_Sheet.html)
· [Session Management](https://cheatsheetseries.owasp.org/cheatsheets/Session_Management_Cheat_Sheet.html)
· [File Upload](https://cheatsheetseries.owasp.org/cheatsheets/File_Upload_Cheat_Sheet.html)

## Local build

```bash
# Copy RPMs from gh-pages checkout into repo/
mkdir -p docker/8.5/photon/rpm/repo
cp /path/to/gh-pages/x86_64/*.rpm docker/8.5/photon/rpm/repo/
cp /path/to/gh-pages/RPM-GPG-KEY-photon-php docker/8.5/photon/rpm/

docker build --target cli -f docker/8.5/photon/rpm/Dockerfile \
  -t php:8.5.14-cli-photon docker/8.5/photon

docker build --target fpm -f docker/8.5/photon/rpm/Dockerfile \
  -t php:8.5.14-fpm-photon docker/8.5/photon
```

## Usage

```bash
# CLI
docker run --rm -it ghcr.io/lemric/php85-photon-cli:8.5.14 php -v
docker run --rm ghcr.io/lemric/php85-photon-cli:8.5.14 php script.php

# FPM
docker network create php-backend
docker run -d --name php-fpm --network php-backend ghcr.io/lemric/php85-photon-fpm:8.5.14
```

PHP binaries and configuration use RPM paths (`/usr/bin/php`, `/etc/php85/`).

## Nginx + FPM

The FPM image exposes port **9000** only. Use a separate nginx container as reverse proxy.

```bash
cd docker/8.5/photon
docker compose up --build
# http://localhost:8080
```

### Nginx `Permission denied` on `/etc/nginx/client_body_temp`

This happens when nginx runs as **non-root** (Kubernetes `runAsNonRoot`, `nginxinc/nginx-unprivileged`, etc.) but the config still has:

- `user nginx;` at the top level (ignored without root — harmless warning)
- temp paths under `/etc/nginx/` (not writable)

**Fix:** point temp directories to `/tmp` or `/var/cache/nginx` and drop the `user` directive:

```nginx
pid /tmp/nginx.pid;

http {
    client_body_temp_path /tmp/nginx/client_body;
    proxy_temp_path /tmp/nginx/proxy;
    fastcgi_temp_path /tmp/nginx/fastcgi;
    # ...
}
```

Use the provided `docker/8.5/photon/nginx/nginx.conf` or base image `nginxinc/nginx-unprivileged`.

### FPM rejects nginx (`Connection refused` / timeout)

Default RPM pool `www.conf` sets `listen.allowed_clients = 127.0.0.1`. The FPM Docker image removes this via `php-fpm-docker.conf` so nginx in another container can connect on `php-fpm:9000`.

## RPM vs source-compile Docker

| | `rpm/` (CI) | `cli/` + `fpm/` (legacy) |
|---|---|---|
| PHP source | Published RPMs | Compiled from php.net |
| Binary path | `/usr/bin/php` | `/usr/local/bin/php` |
| Config | `/etc/php85/` | `/usr/local/etc/php/` |
| Extensions | Pre-built RPMs (redis, igbinary, …) | `docker-php-ext-install` |
| CI trigger | After RPM publish | Manual only |
