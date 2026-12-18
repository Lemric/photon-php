#!/bin/bash
# build-rpm.sh — Build PHP and PECL-extension RPMs for Photon OS
#
# PHP_SERIES selects the PHP series (packaging/series/<NN>.conf), default 85.
# Extensions are built from upstream VCS tarballs, not from pecl.php.net.
#
# Dependency order (each stage installs into the local repo, then tdnf):
#   1. re2c      — Photon ships 1.x; PHP needs >= 3.x
#   2. libzip    — not in Photon repos; required by php<NN>-zip
#   3. rabbitmq-c — not in Photon repos; required by php<NN>-pecl-amqp
#   4. php<NN>     — requires re2c >= 3 and libzip-devel
#   5. extensions — require php<NN>-devel
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=rpm-gpg-common.sh
source "${SCRIPT_DIR}/rpm-gpg-common.sh"
# shellcheck source=php-series.sh
source "${SCRIPT_DIR}/php-series.sh"

ARCH="${ARCH:-$(uname -m)}"
DIST="${DIST:-photon5}"
RELEASE="${RELEASE:-1}"
TARGET="${1:-all}"

RPMBUILD_DIR="${RPMBUILD_DIR:-${PROJECT_ROOT}/.rpmbuild}"
OUTPUT_DIR="${OUTPUT_DIR:-${PROJECT_ROOT}/repo/${ARCH}}"
PUBLISHED_DIR="${PUBLISHED_DIR:-}"

# Ordered stages — do not reorder without updating BuildRequires in specs.
BUILD_STAGES=(re2c libzip rabbitmq-c php extensions)

log() { echo "[build-rpm] $*"; }

refresh_local_repo() {
    OUTPUT_DIR="${OUTPUT_DIR}" REPO_ID=photon-php-build \
        "${SCRIPT_DIR}/setup-local-repo.sh"
}

binary_rpms_in_output() {
    local pattern="${1:?pattern required}"
    local -A seen=()
    local dir rpm base results=()

    for dir in "${OUTPUT_DIR}" ${PUBLISHED_DIR:+"${PUBLISHED_DIR}"}; do
        [ -d "${dir}" ] || continue
        while IFS= read -r rpm; do
            [ -n "${rpm}" ] || continue
            base="$(basename "${rpm}")"
            [ -n "${seen[${base}]+x}" ] && continue
            seen["${base}"]=1
            results+=("${rpm}")
        done < <(find "${dir}" -maxdepth 1 -name "${pattern}" ! -name '*.src.rpm' -type f 2>/dev/null | sort)
    done

    if [ "${#results[@]}" -gt 0 ]; then
        printf '%s\n' "${results[@]}"
    fi
}

install_from_local_repo() {
    local pkg="${1:?package name required}"
    local rpms
    rpms="$(binary_rpms_in_output "${pkg}-*.${ARCH}.rpm" | tr '\n' ' ')"
    if [ -z "${rpms}" ]; then
        log "ERROR: package ${pkg} not found in ${OUTPUT_DIR}${PUBLISHED_DIR:+ or ${PUBLISHED_DIR}}" >&2
        return 1
    fi
    refresh_local_repo
    log "Installing ${pkg} via rpm"
    # tdnf file:// repos fail on bind mounts in CI (Solv I/O error) — rpm -Uvh is reliable.
    # shellcheck disable=SC2086
    rpm -Uvh --replacepkgs ${rpms}
}

re2c_version_ok() {
    command -v re2c >/dev/null 2>&1 || return 1
    local ver
    ver="$(re2c --version 2>&1 | grep -oE '[0-9]+\.[0-9]+' | head -1 || echo 0)"
    awk "BEGIN {exit !(${ver:-0} >= 3.0)}"
}

libzip_installed() {
    pkg-config --exists libzip 2>/dev/null || rpm -q libzip-devel >/dev/null 2>&1
}

rabbitmq_c_installed() {
    rpm -q rabbitmq-c-devel >/dev/null 2>&1
}

igbinary_build_headers_installed() {
    test -f /usr/include/php${PHP_MAJOR}/php/ext/igbinary/igbinary.h
}

ensure_igbinary() {
    if igbinary_build_headers_installed; then
        log "php${PHP_MAJOR}-pecl-igbinary headers already installed"
        return 0
    fi
    if [ -n "$(binary_rpms_in_output "php${PHP_MAJOR}-pecl-igbinary-*.${ARCH}.rpm")" ]; then
        log "Installing pre-built php${PHP_MAJOR}-pecl-igbinary from local/published repo"
        install_from_local_repo php${PHP_MAJOR}-pecl-igbinary
        igbinary_build_headers_installed && return 0
    fi
    log "Building php${PHP_MAJOR}-pecl-igbinary (redis requires igbinary.h headers)"
    build_spec "${PROJECT_ROOT}/extensions/igbinary.spec"
    install_from_local_repo php${PHP_MAJOR}-pecl-igbinary
    igbinary_build_headers_installed || {
        log "ERROR: php${PHP_MAJOR}-pecl-igbinary with headers required before building redis" >&2
        return 1
    }
}

php_devel_installed() {
    [ "$(rpm -q --qf '%{VERSION}' "php${PHP_MAJOR}-devel" 2>/dev/null || true)" = "${PHP_VERSION}" ]
}

install_php_stack() {
    local rpms stack_dir="${OUTPUT_DIR}"
    if compgen -G "${RPMBUILD_DIR}/RPMS/${ARCH}/php${PHP_MAJOR}-${PHP_VERSION}-*.${ARCH}.rpm" >/dev/null; then
        stack_dir="${RPMBUILD_DIR}/RPMS/${ARCH}"
    fi
    rpms="$(
        find "${stack_dir}" -maxdepth 1 \
            \( -name "php${PHP_MAJOR}-${PHP_VERSION}-*.${ARCH}.rpm" \
               -o -name "php${PHP_MAJOR}-*-${PHP_VERSION}-*.${ARCH}.rpm" \) \
            ! -name "php${PHP_MAJOR}-pecl-*" ! -name '*.src.rpm' -type f 2>/dev/null \
            | sort | tr '\n' ' '
    )"
    if [ -z "${rpms}" ]; then
        log "ERROR: PHP ${PHP_VERSION} packages not found in ${OUTPUT_DIR}" >&2
        return 1
    fi
    refresh_local_repo
    log "Installing PHP stack (single transaction for circular Requires)"
    # php${PHP_MAJOR} <-> php${PHP_MAJOR}-common have circular Requires — one rpm -Uvh for all core packages.
    # shellcheck disable=SC2086
    rpm -Uvh --replacepkgs ${rpms}
}

fetch_remote_sources() {
    local spec_file="$1"
    local spec_name
    spec_name="$(basename "${spec_file}")"
    local spec_path="${RPMBUILD_DIR}/SPECS/${spec_name}"
    local spec_dir="${RPMBUILD_DIR}/SPECS"
    local sourcedir="${RPMBUILD_DIR}/SOURCES"
    local urls=""

    mkdir -p "${sourcedir}"

    if ! command -v rpmspec >/dev/null 2>&1; then
        log "ERROR: rpmspec not found — cannot expand Source URLs for ${spec_name}" >&2
        return 1
    fi

    # Run rpmspec from SPECS/ so %include fragments (php-*.spec, macros.inc) resolve.
    urls="$(cd "${spec_dir}" && rpmspec -P \
        "${PHP_RPM_DEFINES[@]}" \
        --define "_topdir ${RPMBUILD_DIR}" \
        --define "dist .${DIST}" \
        "${spec_name}" 2>/dev/null \
        | grep -E '^Source[0-9]+:[[:space:]]*https?://' \
        | sed -E 's/^Source[0-9]+:[[:space:]]*//' || true)"

    if [ -z "${urls}" ]; then
        local version="" name=""
        version="$(cd "${spec_dir}" && rpmspec -q --qf '%{version}' \
            "${PHP_RPM_DEFINES[@]}" \
            --define "_topdir ${RPMBUILD_DIR}" \
            --define "dist .${DIST}" \
            "${spec_name}" 2>/dev/null || true)"
        name="$(cd "${spec_dir}" && rpmspec -q --qf '%{name}' \
            "${PHP_RPM_DEFINES[@]}" \
            --define "_topdir ${RPMBUILD_DIR}" \
            --define "dist .${DIST}" \
            "${spec_name}" 2>/dev/null || true)"
        while IFS= read -r line; do
            [[ "${line}" =~ ^Source[0-9]+[[:space:]]*:[[:space:]]*(https?://.+) ]] || continue
            local url="${BASH_REMATCH[1]}"
            url="${url//%\{version\}/${version}}"
            url="${url//%\{name\}/${name}}"
            [[ "${url}" == *"%{"* ]] && continue
            urls+="${url}"$'\n'
        done < "${spec_path}"
    fi

    if [ -z "${urls}" ]; then
        log "ERROR: no remote Source URLs found in ${spec_name}" >&2
        return 1
    fi

    while IFS= read -r url; do
        [ -n "${url}" ] || continue
        local dest="${sourcedir}/$(basename "${url}")"
        if [ -f "${dest}" ]; then
            log "Source already present: $(basename "${dest}")"
            continue
        fi
        log "Downloading source: ${url}"
        curl -fSL --retry 5 --retry-delay 5 --retry-all-errors -o "${dest}" "${url}"
    done <<< "${urls}"
}

setup_rpmbuild() {
    log "Setting up rpmbuild tree at ${RPMBUILD_DIR}"
    mkdir -p "${RPMBUILD_DIR}"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}
    mkdir -p "${OUTPUT_DIR}"
}

build_spec() {
    local spec_file="$1"
    local spec_name patch archive
    spec_name="$(basename "${spec_file}")"

    log "Building ${spec_name} for ${ARCH}"

    cp -f "${spec_file}" "${RPMBUILD_DIR}/SPECS/${spec_name}"

    if [[ "${spec_name}" == "php.spec" ]]; then
        cp -f "${PROJECT_ROOT}/packaging/php-"*.spec "${RPMBUILD_DIR}/SPECS/"
        cp -f "${PROJECT_ROOT}/packaging/configs/"* "${RPMBUILD_DIR}/SOURCES/"
    fi

    if [[ "${spec_file}" == */extensions/* ]]; then
        if [[ "${PHP_MAJOR}" == 86 ]]; then
            for patch in "${PROJECT_ROOT}/extensions/patches/${spec_name%.spec}-"*.patch; do
                [[ -f "$patch" ]] && cp "$patch" "${RPMBUILD_DIR}/SOURCES/"
            done
        fi
        cp -f "${PROJECT_ROOT}/extensions/macros.inc" "${RPMBUILD_DIR}/SPECS/"
    fi

    fetch_remote_sources "${spec_file}"
    if [[ "${spec_name}" == "php.spec" ]]; then
        archive="${PHP_SRCURL##*/}"
        archive="${archive//'%{php_srcver}'/${PHP_SRCVER}}"
        echo "${PHP_SHA256}  ${RPMBUILD_DIR}/SOURCES/${archive}" | sha256sum -c -
    fi

    (cd "${RPMBUILD_DIR}/SPECS" && rpmbuild -ba \
        "${PHP_RPM_DEFINES[@]}" \
        --define "_topdir ${RPMBUILD_DIR}" \
        --define "_sourcedir ${RPMBUILD_DIR}/SOURCES" \
        --define "dist .${DIST}" \
        --target "${ARCH}" \
        "${spec_name}")

    find "${RPMBUILD_DIR}/RPMS/${ARCH}" -name '*.rpm' ! -name '*.src.rpm' \
        -exec cp -f {} "${OUTPUT_DIR}/" \;
    find "${RPMBUILD_DIR}/SRPMS" -name '*.src.rpm' -exec cp -f {} "${OUTPUT_DIR}/" \; 2>/dev/null || true

    shopt -s nullglob
    for _signed_rpm in "${OUTPUT_DIR}"/*.rpm; do
        [[ "${_signed_rpm}" == *.src.rpm ]] && continue
        rpm_gpg_sign_file "${_signed_rpm}"
    done

    refresh_local_repo
}

ensure_re2c() {
    if re2c_version_ok; then
        log "re2c $(re2c --version 2>&1 | grep -oE '[0-9]+\.[0-9]+' | head -1) already available"
        return 0
    fi
    if [ -n "$(binary_rpms_in_output "re2c-*.${ARCH}.rpm")" ]; then
        log "Installing pre-built re2c from ${OUTPUT_DIR}"
        install_from_local_repo re2c
        re2c_version_ok && return 0
    fi
    build_re2c
}

ensure_libzip() {
    if libzip_installed; then
        log "libzip-devel already installed"
        return 0
    fi
    if [ -n "$(binary_rpms_in_output "libzip-*.${ARCH}.rpm")" ]; then
        log "Installing pre-built libzip from ${OUTPUT_DIR}"
        install_from_local_repo libzip
        install_from_local_repo libzip-devel
        libzip_installed && return 0
    fi
    build_libzip
}

ensure_rabbitmq_c() {
    if rabbitmq_c_installed; then
        log "rabbitmq-c-devel already installed"
        return 0
    fi
    if tdnf info rabbitmq-c-devel >/dev/null 2>&1; then
        tdnf install -y rabbitmq-c-devel
        return 0
    fi
    if [ -n "$(binary_rpms_in_output "rabbitmq-c-*.${ARCH}.rpm")" ]; then
        log "Installing pre-built rabbitmq-c from ${OUTPUT_DIR}"
        install_from_local_repo rabbitmq-c
        install_from_local_repo rabbitmq-c-devel
        rabbitmq_c_installed && return 0
    fi
    build_rabbitmq_c
}

ensure_php() {
    if php_devel_installed; then
        log "php${PHP_MAJOR}-devel ${PHP_VERSION} already installed"
        return 0
    fi
    if [ -n "$(binary_rpms_in_output "php${PHP_MAJOR}-devel-${PHP_VERSION}-*.${ARCH}.rpm")" ]; then
        log "Installing pre-built PHP ${PHP_VERSION} from ${OUTPUT_DIR}"
        install_php_stack
        php_devel_installed && return 0
    fi
    build_php
}

build_re2c() {
    log "Stage 1/5: re2c >= 3.x (PHP build dependency)"
    build_spec "${PROJECT_ROOT}/packaging/re2c.spec"
    install_from_local_repo re2c
    re2c_version_ok || { log "ERROR: re2c >= 3 not available after install"; exit 1; }
    re2c --version
}

build_libzip() {
    log "Stage 2/5: libzip (php${PHP_MAJOR}-zip dependency)"
    build_spec "${PROJECT_ROOT}/packaging/libzip.spec"
    install_from_local_repo libzip
    install_from_local_repo libzip-devel
}

build_rabbitmq_c() {
    log "Stage 3/5: rabbitmq-c (php${PHP_MAJOR}-pecl-amqp dependency)"
    build_spec "${PROJECT_ROOT}/packaging/rabbitmq-c.spec"
    install_from_local_repo rabbitmq-c
    install_from_local_repo rabbitmq-c-devel
}

build_php() {
    log "Stage 4/5: PHP ${PHP_VERSION}${PHP_PRERELEASE} (requires re2c >= 3, libzip-devel)"
    ensure_re2c
    ensure_libzip

    build_spec "${PROJECT_ROOT}/packaging/php.spec"

    log "Installing PHP RPMs for extension builds"
    install_php_stack

    php_devel_installed || { log "ERROR: php${PHP_MAJOR}-devel not installed"; exit 1; }
}

imagick_build_available() {
    pkg-config ImageMagick --exists 2>/dev/null \
        || rpm -q ImageMagick-devel >/dev/null 2>&1
}

PECL_EXTENSIONS=(igbinary redis apcu amqp imagick xdebug)

build_single_extension() {
    local ext="${1:?extension name required}"
    ensure_re2c
    ensure_libzip
    ensure_php
    if [ "${ext}" = amqp ]; then
        ensure_rabbitmq_c
    fi
    if [ "${ext}" = redis ]; then
        ensure_igbinary
    fi
    if [ "${ext}" = imagick ] && ! imagick_build_available; then
        log "Skipping imagick — ImageMagick-devel not available on this platform"
        return 0
    fi

    export PHP_CONFIG=/usr/bin/php-config
    export PHP_PREFIX=/usr

    log "Building extension: ${ext}"
    build_spec "${PROJECT_ROOT}/extensions/${ext}.spec"
    install_from_local_repo "php${PHP_MAJOR}-pecl-${ext}"
}

build_extensions() {
    log "Stage 5/5: PECL extensions (require php${PHP_MAJOR}-devel)"
    local ext
    for ext in "${PECL_EXTENSIONS[@]}"; do
        build_single_extension "${ext}"
    done
}

run_stage() {
    case "${1}" in
        re2c) build_re2c ;;
        libzip) ensure_re2c; build_libzip ;;
        rabbitmq-c) build_rabbitmq_c ;;
        php) build_php ;;
        extensions) build_extensions ;;
        *) echo "Unknown stage: ${1}" >&2; return 1 ;;
    esac
}

main() {
    setup_rpmbuild
    rpm_gpg_require_ci
    rpm_gpg_setup

    case "${TARGET}" in
        re2c) run_stage re2c ;;
        libzip) run_stage libzip ;;
        rabbitmq-c) run_stage rabbitmq-c ;;
        php) run_stage php ;;
        extensions) run_stage extensions ;;
        extension:*)
            build_single_extension "${TARGET#extension:}"
            ;;
        deps)
            run_stage re2c
            run_stage libzip
            run_stage rabbitmq-c
            ;;
        all)
            for stage in "${BUILD_STAGES[@]}"; do
                run_stage "${stage}"
            done
            ;;
        *)
            echo "Usage: $0 [re2c|libzip|rabbitmq-c|php|extensions|extension:NAME|deps|all]" >&2
            echo "  re2c            — bootstrap re2c >= 3.x" >&2
            echo "  libzip          — re2c, then libzip" >&2
            echo "  rabbitmq-c      — rabbitmq-c only" >&2
            echo "  php             — re2c, libzip, then php${PHP_MAJOR}" >&2
            echo "  extensions      — full chain through php${PHP_MAJOR}, then PECL" >&2
            echo "  extension:NAME  — single PECL extension (e.g. extension:redis)" >&2
            echo "  deps            — bootstrap packages only (re2c, libzip, rabbitmq-c)" >&2
            echo "  all             — complete repository (default)" >&2
            exit 1
            ;;
    esac

    log "RPMs written to ${OUTPUT_DIR}"
    ls -la "${OUTPUT_DIR}"/*.rpm 2>/dev/null || true
}

main "$@"
