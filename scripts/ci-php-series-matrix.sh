#!/bin/bash
# Emit the supported releases selected by optional series and version filters.
set -euo pipefail
requested_series="${1:-all}"
requested_version="${2:-}"
entries=()
for series in 85 86; do
    source "packaging/series/${series}.conf"
    [[ "$requested_series" == all || "$requested_series" == "${series}" ]] || continue
    [[ -z "$requested_version" || "$requested_version" == "${PHP_VERSION}" ]] || continue
    entries+=("{\"series\":\"${series}\",\"version\":\"${PHP_VERSION}\"}")
done
if (( ${#entries[@]} == 0 )); then
    echo "No supported release matches the requested PHP series and version" >&2
    exit 1
fi
IFS=,
printf '[%s]\n' "${entries[*]}"
