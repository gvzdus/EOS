#!/bin/bash
# Tests the built packages in containers of the target distributions.
#
# Usage: packaging/test.sh [image ...]   (default: all supported images)
#        PLATFORM=linux/amd64 packaging/test.sh ...   (other architecture)
#        REPO_URL=https://... packaging/test.sh ...   (install from the published repository)
#        REPO_URL=https://... UPGRADE=1 packaging/test.sh ...   (update published -> built)
# The packages are taken from dist/packages/ (see build.sh).
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
engine=${CONTAINER_ENGINE:-docker}
platform=${PLATFORM:-}

if [ "$#" -eq 0 ]; then
    set -- debian:12 debian:13 ubuntu:22.04 ubuntu:24.04 ubuntu:26.04 \
        almalinux:8 almalinux:9 almalinux:10 fedora:latest amazonlinux:2023
fi

failed=()
for image in "$@"; do
    "$engine" run --rm ${platform:+--platform "$platform"} \
        -v "$root:/src:ro" -v "$root/dist/packages:/packages:ro" \
        ${REPO_URL:+-e REPO_URL="$REPO_URL"} ${UPGRADE:+-e UPGRADE="$UPGRADE"} \
        "$image" /bin/bash /src/packaging/scripts/test-inside.sh || failed+=("$image")
done

if [ "${#failed[@]}" -gt 0 ]; then
    echo "FAILED: ${failed[*]}" >&2
    exit 1
fi
echo "All tests passed: $*"
