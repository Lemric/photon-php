# Photon PHP — PHP 8.5 and 8.6 RPM Repository for VMware Photon OS

Production-ready RPM packaging system for **PHP 8.5.14 and 8.6.0** compiled from official [php.net](https://www.php.net/) sources, targeting **VMware Photon OS 5.x** with full `tdnf` compatibility.

## Features

- PHP 8.5.14 and 8.6.0 built from source with optimized flags (`-O2`, LTO, stack protector, FORTIFY_SOURCE)
- Split RPM subpackages: CLI, FPM, OPcache, and 15+ standard extensions
- PECL extensions: redis, igbinary, apcu, amqp, imagick, xdebug
- Production PHP-FPM configuration with security hardening
- Multi-architecture builds: `x86_64` and `aarch64` via Docker Buildx + QEMU
- Public RPM repository via GitHub Pages: **https://pkgs.photon.lemric.com**
- Kubernetes-ready Docker images (docker-library/php compatible layout)

## Project structure

```
├── .github/workflows/     # CI/CD pipelines
├── packaging/             # PHP, re2c, rabbitmq-c RPM specs
├── extensions/            # PECL extension specs
├── docker/                # Photon OS docker-library/php compatible images
│   └── 8.5/photon/        # CLI + FPM
├── pages/                 # GitHub Pages templates (deployed to gh-pages branch)
├── scripts/               # Build automation
└── repo/                  # Local build output (not committed)
```

## Requirements

- VMware Photon OS 5.x (or `photon:5.0` Docker image)
- `tdnf`, `rpm-build`, `createrepo_c`
- Root access for local builds
- Docker + Buildx + QEMU for multi-arch builds

## Local build

### 1. Install build dependencies

On a Photon OS 5.x host or container:

```bash
git clone https://github.com/YOUR_ORG/photon-php.git
cd photon-php
sudo ./scripts/install-build-deps.sh
```

### 2. Build RPMs

```bash
# Build everything (re2c → PHP → extensions)
sudo ./scripts/build-rpm.sh all

# Or step by step:
sudo ./scripts/build-rpm.sh re2c      # re2c >= 3.x (required by PHP 8.5)
sudo ./scripts/build-rpm.sh php       # PHP core + extensions
sudo ./scripts/build-rpm.sh extensions # PECL extensions only
```

RPMs are written to `repo/$(uname -m)/`.

### 3. Create repository

```bash
sudo ./scripts/build-repo.sh
```

### 4. Build with Docker (recommended)

```bash
# Builder image
docker build -f docker/Dockerfile.builder -t photon-php-builder .

# Build RPMs
docker run --rm -v "$(pwd):/build" -w /build photon-php-builder all

# Create repo metadata
docker run --privileged --rm -v "$(pwd):/build" -w /build photon:5.0 \
  bash -c "tdnf install -y createrepo_c && ./scripts/build-repo.sh"
```

### Multi-architecture build

```bash
docker buildx create --use --name photon-builder 2>/dev/null || true

for ARCH in x86_64 aarch64; do
  PLATFORM=$([ "$ARCH" = "aarch64" ] && echo "linux/arm64" || echo "linux/amd64")
  docker run --privileged --rm --platform "$PLATFORM" \
    -v "$(pwd):/build" -w /build \
    -e ARCH="$ARCH" \
    -e OUTPUT_DIR="/build/repo/$ARCH" \
    photon:5.0 \
    bash -c "chmod +x scripts/*.sh && scripts/install-build-deps.sh && scripts/build-rpm.sh all"
done

docker run --privileged --rm -v "$(pwd):/build" -w /build photon:5.0 \
  bash -c "tdnf install -y createrepo_c && ./scripts/build-repo.sh"
```

## Installing RPMs

### From GitHub Pages (recommended)

Public repository: **https://pkgs.photon.lemric.com**

```bash
curl -fsSL https://pkgs.photon.lemric.com/photon-php.repo \
  -o /etc/yum.repos.d/photon-php.repo

tdnf makecache
tdnf install -y php85 php85-fpm php85-opcache
```

Or configure manually:

```bash
ARCH=$(uname -m)

cat > /etc/yum.repos.d/photon-php.repo << EOF
[photon-php]
name=Photon PHP 8.5
baseurl=https://pkgs.photon.lemric.com/\${ARCH}
enabled=1
gpgcheck=0
EOF

tdnf makecache
```

### From local build

### Install packages

```bash
# Minimal web stack
tdnf install -y php85 php85-fpm php85-opcache

# Full production stack
tdnf install -y \
  php85 php85-cli php85-fpm php85-common php85-opcache \
  php85-mbstring php85-intl php85-xml php85-curl php85-gd \
  php85-zip php85-bcmath php85-sodium php85-phar php85-mysqlnd php85-pgsql \
  php85-pecl-redis php85-pecl-igbinary
```

### Verify installation

```bash
php -v
php -m
php -r 'var_export(defined("PASSWORD_ARGON2ID"));'  # Argon2 in php85-cli (libargon2)
php-fpm -t
systemctl enable --now php85-php-fpm
```

## PHP configuration

| Path | Purpose |
|------|---------|
| `/etc/php85/php.ini` | Main PHP configuration (production) |
| `/etc/php85/conf.d/` | Extension `.ini` drop-ins |
| `/etc/php85/php-fpm.conf` | FPM global config |
| `/etc/php85/php-fpm.d/www.conf` | Default pool |
| `/usr/lib64/php85/modules/` | PHP extension `.so` files |

### Security defaults

- `expose_php = Off`
- `display_errors = Off`, `log_errors = On`
- Dangerous functions disabled (`exec`, `shell_exec`, etc.)
- FPM: `clear_env = yes`, `security.limit_extensions = .php`
- OPcache: `validate_timestamps = 0` (production), JIT tracing enabled

## Docker images (Photon OS)

Production images are built from GPG-signed RPMs and published to GHCR after each successful RPM CI run.

| Image | Role |
|-------|------|
| `ghcr.io/lemric/php85-photon-base`, `ghcr.io/lemric/php86-photon-base` | Core modules (extend with your own SAPI) |
| `ghcr.io/lemric/php85-photon-cli`, `ghcr.io/lemric/php86-photon-cli` | PHP CLI |
| `ghcr.io/lemric/php85-photon-fpm`, `ghcr.io/lemric/php86-photon-fpm` | PHP-FPM |

See [docker/README.md](docker/README.md) for local build instructions.

### Usage

```bash
docker run --rm -it ghcr.io/lemric/php85-photon-cli:8.5.14 php -v
docker network create php-backend
docker run -d --name php-fpm --network php-backend ghcr.io/lemric/php85-photon-fpm:8.5.14
```

Legacy source-compile Dockerfiles (`docker/8.5/photon/cli`, `docker/8.5/photon/fpm`) remain for local development without published RPMs.

### Kubernetes (FPM)

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: php-fpm
spec:
  replicas: 2
  selector:
    matchLabels:
      app: php-fpm
  template:
    metadata:
      labels:
        app: php-fpm
    spec:
      containers:
        - name: php-fpm
          image: php:8.5.14-fpm-photon
          ports:
            - containerPort: 9000
          readinessProbe:
            exec:
              command: ["php-fpm", "-t"]
            initialDelaySeconds: 5
          livenessProbe:
            exec:
              command: ["php-fpm", "-t"]
            periodSeconds: 30
```

See [docker/README.md](docker/README.md) for details.

### RPM vs Docker

| | RPM (`tdnf`) | Docker |
|---|---|---|
| Distribution | https://pkgs.photon.lemric.com | Container image |
| Binary | `/usr/bin/php` | `/usr/local/bin/php` |
| Configuration | `/etc/php85/` | `/usr/local/etc/php/` |
| Compatibility | Photon OS native | docker-library/php |
| Extensions | Separate RPMs | `docker-php-ext-install` |

The production Docker images install the same Photon RPMs. The legacy source-build images use the upstream PHP 8.5.14 tarball.

## GitHub Pages

The RPM repository is published to the dedicated **`gh-pages`** branch and served at **https://pkgs.photon.lemric.com**.

| Branch | Contents |
|--------|----------|
| `main` | Source code, specs, CI workflows |
| `gh-pages` | RPM packages only (`x86_64/`, `aarch64/`, repo metadata) |

The `gh-pages` branch is updated incrementally by CI workflows after each package build. Do not commit source code to `gh-pages`.

### GitHub repository settings

1. **Settings → Pages → Build and deployment**
2. **Source:** Deploy from a branch
3. **Branch:** `gh-pages` / `/ (root)`
4. **Custom domain:** `pkgs.photon.lemric.com`
5. Enable **Enforce HTTPS** after DNS propagation

### DNS configuration

| Type | Name | Value |
|------|------|-------|
| CNAME | `pkgs.photon` | `<org>.github.io` |

4. Enable **Enforce HTTPS** after DNS propagation.

## GitHub Actions

| Workflow | Trigger | Purpose |
|----------|---------|---------|
| `ci.yml` | Push/PR to main, manual | Build bootstrap RPMs only when spec Version/Release changed; publish RPMs; reindex on every push to main |
| `build-php.yml` | After bootstrap, manual | Build PHP/PECL only when spec Version/Release changed; publish RPMs; reindex after each run |
| `docker-image.yml` | After successful PHP build, manual | Build/push Docker image from published RPMs on gh-pages |

### Manual PHP rebuild (without rebuilding bootstrap)

Actions → **Build PHP RPMs** → Run workflow. Uses bootstrap packages already on `gh-pages`.

### Manual Docker rebuild (without rebuilding RPMs)

Actions → **Docker PHP (from published RPMs)** → Run workflow. Uses packages already on `gh-pages`.

## Updating PHP

PHP series are defined in `packaging/series/<NN>.conf` (`85`, `86`); the specs
contain no hard-coded version. `scripts/build-rpm.sh` reads the series selected
by `PHP_SERIES` (default `85`) and passes it to `rpmbuild` as macros.

1. Edit `PHP_VERSION` (and `PHP_PRERELEASE` for an RC) in `packaging/series/<NN>.conf`
2. Add a changelog entry in `packaging/php.spec`
3. Bump `Release` in `extensions/*.spec` so the extensions are rebuilt against the new PHP
4. Build: `PHP_SERIES=85 ./scripts/build-rpm.sh all`
5. Tag and release: `git tag php-8.5.X && git push origin php-8.5.X`

Only one PHP series can be installed on a host at a time (`php85` and `php86`
conflict); build each series in a separate container or CI run
(`php_series` input of the **Build PHP RPMs** workflow).

The RPM and Docker workflows default to both stable releases, PHP 8.5.14 and
PHP 8.6.0, on x86_64 and aarch64. Select a single series in a manual run
with `php_series`. Both source archives come from php.net. Update
`PHP_SHA256` alongside the version in the series configuration.
Docker publishes separate `php85-photon` and `php86-photon` image families.
Each has base, CLI and FPM variants and its own version and latest tags.
The optional debugger RPM uses Xdebug 3.5.3 for PHP 8.5 and upstream
3.6.0alpha1 for PHP 8.6. The production images exclude the debugger.

Extension sources come from the upstream VCS tags (GitHub), not from pecl.php.net,
which is being retired in favour of PIE.

## Dependencies not in Photon OS

Some packages may not exist in default Photon OS 5.x repositories. This project provides specs to build them:

| Package | Spec | Required for |
|---------|------|-------------|
| `re2c` >= 3.x | `packaging/re2c.spec` | PHP 8.5 build |
| `libzip` | `packaging/libzip.spec` | php85-zip extension |
| `rabbitmq-c` | `packaging/rabbitmq-c.spec` | php85-pecl-amqp |

See [packaging/photon-packages.md](packaging/photon-packages.md) for Photon OS vs Fedora package name mapping.

Build order is handled automatically by `scripts/build-rpm.sh`.

### ImageMagick

If `ImageMagick-devel` is not available in Photon repos:

```bash
# Check availability
tdnf info ImageMagick-devel

# If missing, install from Photon contrib or build from source
# then rebuild: ./scripts/build-rpm.sh extensions
```

## Build flags

```spec
CFLAGS  = -O2 -flto=auto -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
LDFLAGS = -Wl,-z,relro -Wl,-z,now -flto=auto
```

PHP configure includes all required extensions as shared modules for clean RPM splitting. Binaries are stripped to minimize package size.

## RPM hardening

- Files installed only under `/usr`, `/etc`, `/var`
- Correct ownership and permissions (`%defattr`)
- Dedicated `php-fpm` system user
- FPM systemd unit with `ProtectSystem`, `NoNewPrivileges`, syscall filtering
- Rootless Docker compatible

## License

PHP is licensed under the [PHP License v3.01](https://www.php.net/license/3_01.txt). PECL extensions follow their respective licenses. Build scripts and specs in this repository are provided as-is for production use.
