#!/bin/bash
# Builds the Linux packages (.deb and .rpm) of Akkudoktor-EOS in a container.
#
# Usage: packaging/build.sh [amd64|arm64 ...]   (default: architecture of this machine)
# Needs docker (or podman as docker) and python3 >= 3.11 for the version.
# The packages end up in dist/packages/.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=config.env
. "$root/packaging/config.env"

engine=${CONTAINER_ENGINE:-docker}
release=${PKG_RELEASE:-1}

# EOS version, e.g. 0.4.1 or 0.4.1.dev2612161831263021. Package versions sort a
# pre-release before the release with "~" in .deb and .rpm alike.
eos_version=$(python3 "$root/scripts/get_version.py")
pkg_version=$(printf '%s' "$eos_version" | sed -e 's/\.dev/~dev/' -e 's/rc\([0-9]\)/~rc\1/')

if [ "$#" -eq 0 ]; then
    case "$(uname -m)" in
        x86_64|amd64) set -- amd64 ;;
        arm64|aarch64) set -- arm64 ;;
        *) echo "unknown machine $(uname -m); give the architecture" >&2; exit 1 ;;
    esac
fi

out="$root/dist/packages"
mkdir -p "$out"

for arch in "$@"; do
    echo "=== Building $PKG_NAME $pkg_version-$release for $arch"
    "$engine" run --rm --platform "linux/$arch" \
        -v "$root:/src:ro" \
        -v "$out:/out" \
        -v "eos-packaging-uv-cache-$arch:/root/.cache/uv" \
        -e EOS_VERSION="$eos_version" \
        -e PKG_VERSION="$pkg_version" \
        -e PKG_RELEASE="$release" \
        "$BUILD_IMAGE" /bin/bash /src/packaging/scripts/build-inside.sh
done

ls -l "$out"
