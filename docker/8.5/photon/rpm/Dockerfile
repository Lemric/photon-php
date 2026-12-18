# syntax=docker/dockerfile:1.7
# PHP ${PHP_SERIES} on VMware Photon OS 5.x — production images from GPG-signed RPMs.
# Build context: docker/8.5/photon (repo/, RPM-GPG-KEY, scripts under rpm/)
#
# Targets: base | cli | fpm
ARG PHOTON_VERSION=5.0

FROM photon:${PHOTON_VERSION} AS installer
ARG PHP_SERIES=85

LABEL org.opencontainers.image.source="https://github.com/Lemric/photon-php"

COPY rpm/RPM-GPG-KEY-photon-php /etc/pki/rpm-gpg/RPM-GPG-KEY-photon-php
COPY rpm/repo /tmp/repo
COPY rpm/install-php-rpms.sh /usr/local/bin/install-php-rpms.sh
COPY common/photon-runtime-cleanup.sh /usr/local/bin/photon-runtime-cleanup.sh
COPY common/php-fpm-docker.conf /tmp/php-fpm-docker.conf

RUN chmod +x /usr/local/bin/install-php-rpms.sh /usr/local/bin/photon-runtime-cleanup.sh \
    && install-php-rpms.sh all \
    && photon-runtime-cleanup.sh

COPY common/99-security.ini /etc/php${PHP_SERIES}/conf.d/99-security.ini
RUN install -d -m 0700 -o 999 -g 999 /var/lib/php-runtime/sessions /var/lib/php-runtime/uploads /var/lib/php-runtime/tmp

FROM scratch AS runtime
ARG PHP_SERIES=85

COPY --from=installer / /

ENV PHP_FPM_UID=999 \
    PHP_FPM_GID=999

WORKDIR /var/www/html

FROM runtime AS base

USER ${PHP_FPM_UID}:${PHP_FPM_GID}

LABEL org.opencontainers.image.title="PHP ${PHP_SERIES} base (Photon OS)" \
      org.opencontainers.image.description="PHP ${PHP_SERIES} core modules with CLI (RPM deps)"

CMD ["php"]

FROM runtime AS cli

LABEL org.opencontainers.image.title="PHP ${PHP_SERIES} CLI (Photon OS)" \
      org.opencontainers.image.description="PHP ${PHP_SERIES} command-line interface built from native Photon OS RPMs"

USER ${PHP_FPM_UID}:${PHP_FPM_GID}
CMD ["php"]

FROM runtime AS fpm

LABEL org.opencontainers.image.title="PHP ${PHP_SERIES} FPM (Photon OS)" \
      org.opencontainers.image.description="PHP ${PHP_SERIES} FastCGI Process Manager built from native Photon OS RPMs"

USER ${PHP_FPM_UID}:${PHP_FPM_GID}

EXPOSE 9000
STOPSIGNAL SIGQUIT

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["/usr/sbin/php-fpm", "-t"]

CMD ["/usr/sbin/php-fpm", "-F"]
