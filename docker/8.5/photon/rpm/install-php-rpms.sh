#!/bin/bash
# Install PHP 8.5 RPMs from /tmp/repo into a Photon OS container (BUILD stage only).
# Usage: install-php-rpms.sh <common|cli|fpm|all>
set -euo pipefail

VARIANT="${1:?variant required: common|cli|fpm|all}"
PHP_SERIES="${PHP_SERIES:-85}"
case "$PHP_SERIES" in 85|86) ;; *) echo "Unsupported PHP series: $PHP_SERIES" >&2; exit 1 ;; esac
REPO="${REPO_DIR:-/tmp/repo}"

pick_latest() {
    local -a matches=( "${REPO}"/$1 )
    if ((${#matches[@]} == 0)) || [[ ! -e "${matches[0]}" ]]; then
        return 1
    fi
    printf '%s\n' "${matches[@]}" | sort -V | tail -1
}

install_gpg() {
    rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-photon-php
}

tdnf_install() {
    local attempt
    for attempt in 1 2 3; do
        if tdnf install -y "$@"; then
            return 0
        fi
        [ "${attempt}" -lt 3 ] || break
        echo "tdnf install failed (attempt ${attempt}/3); refreshing repository metadata" >&2
        tdnf clean all
        tdnf makecache -q
    done
    return 1
}

collect_existing_rpms() {
    local pattern rpm
    for pattern in "$@"; do
        for rpm in ${pattern}; do
            [ -f "${rpm}" ] || continue
            printf '%s\n' "${rpm}"
        done
    done
}

install_local_rpms() {
    local -a rpms=()
    mapfile -t rpms < <(collect_existing_rpms "$@")

    if [ "${#rpms[@]}" -eq 0 ]; then
        echo "ERROR: no RPM files to install" >&2
        return 1
    fi

    tdnf_install "${rpms[@]}"
}

install_pecl_redis_stack() {
    local igbinary redis
    local -a pecl_rpms=()

    igbinary="$(pick_latest "php${PHP_SERIES}-pecl-igbinary-*.rpm" || true)"
    redis="$(pick_latest "php${PHP_SERIES}-pecl-redis-*.rpm" || true)"

    [ -n "${igbinary}" ] && [ -f "${igbinary}" ] && pecl_rpms+=("${igbinary}")
    [ -n "${redis}" ] && [ -f "${redis}" ] && pecl_rpms+=("${redis}")

    if [ "${#pecl_rpms[@]}" -eq 0 ]; then
        echo "No PECL redis/igbinary RPMs in ${REPO} — skipping"
        return 0
    fi

    tdnf_install "${pecl_rpms[@]}"
}

common_rpms() {
    install_local_rpms \
        "${REPO}"/libzip-[0-9]*.rpm \
        "${REPO}"/php${PHP_SERIES}-common-*.rpm \
        "${REPO}"/php${PHP_SERIES}-cli-*.rpm \
        "${REPO}"/php${PHP_SERIES}-8*.rpm \
        "${REPO}"/php${PHP_SERIES}-opcache-*.rpm \
        "${REPO}"/php${PHP_SERIES}-mbstring-*.rpm \
        "${REPO}"/php${PHP_SERIES}-intl-*.rpm \
        "${REPO}"/php${PHP_SERIES}-xml-*.rpm \
        "${REPO}"/php${PHP_SERIES}-curl-*.rpm \
        "${REPO}"/php${PHP_SERIES}-gd-*.rpm \
        "${REPO}"/php${PHP_SERIES}-zip-*.rpm \
        "${REPO}"/php${PHP_SERIES}-bcmath-*.rpm \
        "${REPO}"/php${PHP_SERIES}-sodium-*.rpm \
        "${REPO}"/php${PHP_SERIES}-sockets-*.rpm \
        "${REPO}"/php${PHP_SERIES}-phar-*.rpm \
        "${REPO}"/php${PHP_SERIES}-mysqlnd-*.rpm \
        "${REPO}"/php${PHP_SERIES}-pgsql-*.rpm
    install_pecl_redis_stack
}

configure_fpm_for_containers() {
  local pool="/etc/php${PHP_SERIES}/php-fpm.d/www.conf"
  [ -f "$pool" ] || return 0

  # FPM retains duplicate php_(admin_)value entries across pool fragments.
  # Remove the host profile's entries before loading the container pool.
  sed -i -E '/^listen\.allowed_clients|^slowlog[[:space:]]*=|^request_slowlog_timeout[[:space:]]*=|^php_admin_value\[(error_log|open_basedir)\]|^php_value\[session.save_path\]/d' "$pool"

  install -d -m 0755 -o php-fpm -g php-fpm /var/log/php${PHP_SERIES}-fpm /var/lib/php${PHP_SERIES}-fpm /tmp/php-fpm
  chmod 1777 /tmp

  if [ -f /tmp/php-fpm-docker.conf ]; then
    install -m 0644 /tmp/php-fpm-docker.conf /etc/php${PHP_SERIES}/php-fpm.d/zz-docker.conf
  fi
}

fpm_rpms() {
    install_local_rpms "${REPO}"/php${PHP_SERIES}-fpm-*.rpm
    configure_fpm_for_containers
    php-fpm -t
}

# photon-updates is occasionally published non-atomically (repodata points to
# RPMs that already return 404). The full Photon repository contains the same
# package history and gives tdnf a consistent provider fallback.
if [ -f /etc/yum.repos.d/photon.repo ]; then
    sed -i '/\[photon\]/,/^$/ s/^enabled=0/enabled=1/' /etc/yum.repos.d/photon.repo
fi

tdnf makecache -q
tdnf_install rpm
# Do not run a full upgrade here. On Photon 5 x86_64 the upgraded solver can
# lose providers from the enabled repository during the same transaction.
# Installing the local RPM set below upgrades only the runtime dependencies it
# actually needs and keeps repository resolution consistent.
install_gpg

case "${VARIANT}" in
    common)
        common_rpms
        ;;
    cli)
        php -v
        ;;
    fpm)
        install_local_rpms "${REPO}"/php${PHP_SERIES}-fpm-*.rpm
        configure_fpm_for_containers
        php-fpm -t
        ;;
    all)
        common_rpms
        fpm_rpms
        php -v
        ;;
    *)
        echo "Unknown variant: ${VARIANT}" >&2
        exit 1
        ;;
esac

tdnf clean all
rm -rf /var/cache/tdnf/* /tmp/repo /tmp/php-fpm-docker.conf 2>/dev/null || true
