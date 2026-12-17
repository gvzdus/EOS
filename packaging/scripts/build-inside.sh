#!/bin/bash
# Builds the .deb and .rpm of Akkudoktor-EOS inside the build container.
#
# Started by packaging/build.sh. Expects the repository read-only at /src, writes the
# packages to /out and needs EOS_VERSION, PKG_VERSION and PKG_RELEASE in the environment.
set -euo pipefail

# shellcheck source=../config.env
. /src/packaging/config.env
export PKG_NAME PKG_USER PKG_MAINTAINER PKG_VENDOR PKG_HOMEPAGE PKG_LICENSE PYTHON_VERSION

machine=$(uname -m)
case "$machine" in
    x86_64) export PKG_ARCH=amd64; nfpm_arch=x86_64 ;;
    aarch64) export PKG_ARCH=arm64; nfpm_arch=arm64 ;;
    *) echo "unsupported architecture: $machine" >&2; exit 1 ;;
esac

prefix="/opt/$PKG_NAME"
tools=/tmp/tools
mkdir -p "$tools/bin"

# --- Build tools (checksums verified) -------------------------------------------------
dnf -q -y install tar gzip findutils >/dev/null

uv_archive="uv-$machine-unknown-linux-gnu.tar.gz"
uv_url="https://github.com/astral-sh/uv/releases/download/$UV_VERSION/$uv_archive"
curl -fsSL -o "$tools/$uv_archive" "$uv_url"
curl -fsSL -o "$tools/$uv_archive.sha256" "$uv_url.sha256"
(cd "$tools" && sha256sum -c "$uv_archive.sha256")
tar -xzf "$tools/$uv_archive" -C "$tools/bin" --strip-components=1

nfpm_archive="nfpm_${NFPM_VERSION}_Linux_${nfpm_arch}.tar.gz"
nfpm_url="https://github.com/goreleaser/nfpm/releases/download/v$NFPM_VERSION"
curl -fsSL -o "$tools/$nfpm_archive" "$nfpm_url/$nfpm_archive"
curl -fsSL -o "$tools/nfpm-checksums.txt" "$nfpm_url/checksums.txt"
(cd "$tools" && grep " $nfpm_archive\$" nfpm-checksums.txt | sha256sum -c -)
tar -xzf "$tools/$nfpm_archive" -C "$tools/bin" nfpm

export PATH="$tools/bin:$PATH"

# --- Python and virtual environment in their final place ------------------------------
# Built directly under /opt/<name>, so absolute paths in the venv are already right.
export UV_PYTHON_INSTALL_DIR="$prefix/python"
export UV_PYTHON_BIN_DIR="$tools/python-bin"
export UV_PYTHON_PREFERENCE=only-managed
export UV_PROJECT_ENVIRONMENT="$prefix/venv"
export UV_LINK_MODE=copy

uv python install "$PYTHON_VERSION"

# uv writes build files next to the project: work on a copy of the sources.
build=/tmp/build
mkdir -p "$build"
cp -a /src/pyproject.toml /src/uv.lock /src/README.md /src/LICENSE /src/NOTICE /src/src "$build/"
# uv also adds a minor-version link (cpython-3.13-linux-...) to the patch-version folder.
# nfpm packs links to folders as empty folders, so the venv must use the real folder.
python_bin=$(find "$prefix/python" -mindepth 3 -maxdepth 3 -type f -path '*/bin/python3.*' \
    -name 'python3.[0-9]*' ! -name '*-config' | head -n 1)
uv venv --python "$python_bin" "$prefix/venv"
(cd "$build" && uv sync --frozen --no-dev --no-editable)

# Leftovers of uv that are not needed at run time.
find "$prefix/python" -mindepth 1 -maxdepth 1 \( -type l -o -name '.lock' -o -name '.temp' \
    -o -name '.cache' \) -exec rm -rf {} +
rm -f "$prefix/venv/.lock" "$prefix/venv/lib64"
# Point the venv at the patch-version folder (uv may have used the minor-version link).
ln -sfn "$python_bin" "$prefix/venv/bin/python"
sed -i -e "s|^home = .*|home = $(dirname "$python_bin")|" "$prefix/venv/pyvenv.cfg"
dir_links=$(find "$prefix" -type l -xtype d)
if [ -n "$dir_links" ]; then
    echo "links to folders would be packed as empty folders: $dir_links" >&2
    exit 1
fi

# Test suites of the dependencies are not needed at run time (about 150 MB).
find "$prefix/venv/lib" -type d -path '*/site-packages/*' -name tests -prune -exec rm -rf {} +
# Byte code is compiled on the target by the postinstall script (about 200 MB less to ship).
find "$prefix" -type d -name __pycache__ -prune -exec rm -rf {} +

python_full=$("$prefix/venv/bin/python" -c 'import platform; print(platform.python_version())')
echo "Python $python_full, EOS $EOS_VERSION, package $PKG_VERSION-$PKG_RELEASE ($PKG_ARCH)"

# --- Files with placeholders ----------------------------------------------------------
mkdir -p /stage
substitute() {
    sed -e "s|@PKG_NAME@|$PKG_NAME|g" \
        -e "s|@PKG_USER@|$PKG_USER|g" \
        -e "s|@EOS_VERSION@|$EOS_VERSION|g" \
        "$1" > "$2"
}
substitute /src/packaging/files/akkudoktor-eos.service.in "/stage/$PKG_NAME.service"
cp /src/packaging/files/eos.env /stage/eos.env
for script in preinstall postinstall preremove postremove posttrans; do
    substitute "/src/packaging/scripts/$script.sh.in" "/stage/$script.sh"
    chmod 0755 "/stage/$script.sh"
done

# --- Packages -------------------------------------------------------------------------
# nfpm does not expand variables in every field: expand the whole definition first.
export PYTHON_VERSION="$python_full"
"$prefix/venv/bin/python" -I -c \
    'import os, sys; sys.stdout.write(os.path.expandvars(open(sys.argv[1]).read()))' \
    /src/packaging/nfpm.yaml > /stage/nfpm.yaml
for packager in deb rpm; do
    nfpm package --config /stage/nfpm.yaml --packager "$packager" --target /out/
done
