#!/bin/bash
# Builds the signed APT and RPM repository of Akkudoktor-EOS inside a container.
#
# Started by packaging/repo.sh. Expects the repository sources read-only at /src, new
# packages at /packages, the repository tree at /repo (updated in place) and the armored
# private signing key at /run/signing-key.asc. With REPO_PUBLISH set, the published
# repository is fetched first (REPO_SSH_COMMAND) and the result is uploaded.
set -euo pipefail

. /src/packaging/config.env

export DEBIAN_FRONTEND=noninteractive
apt-get -qq update >/dev/null
apt-get -qq install -y --no-install-recommends apt-utils createrepo-c rpm gnupg xz-utils \
    rsync openssh-client >/dev/null

if [ -n "${REPO_PUBLISH:-}" ]; then
    echo "=== Fetching the current repository from $REPO_UPLOAD_TARGET"
    rsync -rlt --delete -e "$REPO_SSH_COMMAND" "$REPO_UPLOAD_TARGET" /repo/
fi

export GNUPGHOME=/tmp/gnupg
install -d -m 0700 "$GNUPGHOME"
gpg --batch --quiet --import /run/signing-key.asc
gpg --batch --list-secret-keys "$REPO_KEY_FINGERPRINT" >/dev/null \
    || { echo "signing key $REPO_KEY_FINGERPRINT not found in the given key" >&2; exit 1; }
sign() { gpg --batch --yes --local-user "$REPO_KEY_FINGERPRINT" "$@"; }

apt_dir=/repo/apt
rpm_dir=/repo/rpm
pool="$apt_dir/pool/main/${PKG_NAME:0:1}/$PKG_NAME"
mkdir -p "$pool" "$rpm_dir/x86_64" "$rpm_dir/aarch64"

# --- Add the new packages -------------------------------------------------------------
shopt -s nullglob
for deb in /packages/*.deb; do cp -f "$deb" "$pool/"; done
cat > /tmp/rpmmacros <<MACROS
%_gpg_name $REPO_KEY_FINGERPRINT
%_gpg_path $GNUPGHOME
MACROS
for rpm_file in /packages/*.rpm; do
    arch=$(rpm -qp --qf '%{ARCH}' "$rpm_file" 2>/dev/null)
    cp -f "$rpm_file" "$rpm_dir/$arch/"
    rpmsign --macros "/usr/lib/rpm/macros:/tmp/rpmmacros" --addsign "$rpm_dir/$arch/$(basename "$rpm_file")" >/dev/null
done

# --- Remove packages on request -------------------------------------------------------
# REPO_REMOVE: space-separated file name patterns, matched against the package files only.
if [ -n "${REPO_REMOVE:-}" ]; then
    read -r -a remove_patterns <<< "$REPO_REMOVE"
    for pattern in "${remove_patterns[@]}"; do
        for folder in "$pool" "$rpm_dir/x86_64" "$rpm_dir/aarch64"; do
            for package_file in "$folder"/$pattern; do
                case "$package_file" in
                    *.deb|*.rpm) echo "  removing ${package_file#/repo/}"; rm -f "$package_file" ;;
                esac
            done
        done
    done
fi

# --- Keep the newest versions only ----------------------------------------------------
prune() {  # prune <folder> <glob>: keep the newest REPO_KEEP_VERSIONS files by version
    local files
    mapfile -t files < <(cd "$1" && ls $2 2>/dev/null | sort -V)
    local excess=$(( ${#files[@]} - REPO_KEEP_VERSIONS ))
    for ((i = 0; i < excess; i++)); do rm -f "$1/${files[i]}"; done
}
prune "$pool" "*_amd64.deb"
prune "$pool" "*_arm64.deb"
prune "$rpm_dir/x86_64" "*.rpm"
prune "$rpm_dir/aarch64" "*.rpm"

# --- APT metadata (one suite "stable" for all distributions) --------------------------
dists="$apt_dir/dists/stable"
rm -rf "$dists"
rm -rf "$rpm_dir/x86_64/repodata" "$rpm_dir/aarch64/repodata"
for arch in amd64 arm64; do
    binary="$dists/main/binary-$arch"
    mkdir -p "$binary"
    (cd "$apt_dir" && apt-ftparchive --arch "$arch" packages pool/main) > "$binary/Packages"
    gzip -9kn "$binary/Packages"
    xz -kf "$binary/Packages"
done
apt-ftparchive \
    -o APT::FTPArchive::Release::Origin="$REPO_LABEL" \
    -o APT::FTPArchive::Release::Label="$REPO_LABEL" \
    -o APT::FTPArchive::Release::Suite=stable \
    -o APT::FTPArchive::Release::Codename=stable \
    -o APT::FTPArchive::Release::Architectures="amd64 arm64" \
    -o APT::FTPArchive::Release::Components=main \
    release "$dists" > /tmp/Release
mv /tmp/Release "$dists/Release"
sign --clearsign --output "$dists/InRelease" "$dists/Release"
sign --armor --detach-sign --output "$dists/Release.gpg" "$dists/Release"

# --- RPM metadata (one repository per architecture) -----------------------------------
for arch in x86_64 aarch64; do
    # gzip metadata: dnf on RHEL 8 cannot read zstd-compressed repodata.
    createrepo_c --quiet --update --general-compress-type=gz "$rpm_dir/$arch"
    sign --armor --detach-sign --output "$rpm_dir/$arch/repodata/repomd.xml.asc" \
        "$rpm_dir/$arch/repodata/repomd.xml"
done

# --- Key and repository definitions for users -----------------------------------------
cp "/src/packaging/$REPO_KEY_FILE" "/repo/$PKG_NAME.asc"
cat > "/repo/$PKG_NAME.sources" <<SOURCES
Types: deb
URIs: $REPO_BASE_URL/apt
Suites: stable
Components: main
Architectures: amd64 arm64
Signed-By: /etc/apt/keyrings/$PKG_NAME.asc
SOURCES
cat > "/repo/$PKG_NAME.repo" <<REPO
[$PKG_NAME]
name=$REPO_LABEL
baseurl=$REPO_BASE_URL/rpm/\$basearch
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=$REPO_BASE_URL/$PKG_NAME.asc
REPO

find /repo -type f | sort | sed 's|^/repo/|  |'

if [ -n "${REPO_PUBLISH:-}" ]; then
    echo "=== Uploading to $REPO_UPLOAD_TARGET"
    chmod -R u=rwX,go=rX /repo
    # Packages first, metadata last, so clients never see metadata of missing packages.
    rsync -rltp -e "$REPO_SSH_COMMAND" --exclude 'dists/' --exclude 'repodata/' \
        /repo/ "$REPO_UPLOAD_TARGET"
    rsync -rltp --delete --delay-updates -e "$REPO_SSH_COMMAND" /repo/ "$REPO_UPLOAD_TARGET"
fi
