#!/bin/bash
# Adds the built packages to the signed package repository and publishes it.
#
# Usage: packaging/repo.sh [--publish]
#   REPO_SIGNING_KEY_FILE  armored private signing key (required)
#   REPO_SSH_KEY           SSH key for REPO_UPLOAD_TARGET (needed with --publish)
#   REPO_KNOWN_HOSTS       known_hosts with the host key of the server
#                          (default: ~/.ssh/known_hosts)
#   REPO_PACKAGES_DIR      folder with the packages to add (default: dist/packages/)
#   REPO_REMOVE            space-separated file name patterns of packages to remove from
#                          the repository, e.g. '*~dev2612161831263021-[12][._]*'
# Without --publish the repository is only built in dist/repo/. With --publish the current
# repository is fetched first, the new packages from dist/packages/ are added, and the
# result is uploaded (files that are no longer part of it are deleted on the server).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=config.env
. "$root/packaging/config.env"

engine=${CONTAINER_ENGINE:-docker}
publish=""
[ "${1:-}" = "--publish" ] && publish=1
key_file=${REPO_SIGNING_KEY_FILE:?set REPO_SIGNING_KEY_FILE to the armored private signing key}

repo="$root/dist/repo"
packages_dir=${REPO_PACKAGES_DIR:-$root/dist/packages}
mkdir -p "$repo" "$packages_dir"

# rsync runs in the container: GNU rsync on both ends (the openrsync of macOS hangs with
# the GNU rsync of the server on large files). Keepalives end dead connections, which
# would otherwise keep the single-run lock of rrsync on the server.
ssh_mounts=()
ssh_command="ssh -o BatchMode=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=4"
if [ -n "${REPO_SSH_KEY:-}" ]; then
    ssh_mounts+=(-v "$REPO_SSH_KEY:/run/ssh-key:ro")
    ssh_command+=" -o IdentitiesOnly=yes -i /run/ssh-key"
fi
known_hosts=${REPO_KNOWN_HOSTS:-$HOME/.ssh/known_hosts}
ssh_mounts+=(-v "$known_hosts:/run/known_hosts:ro")
ssh_command+=" -o UserKnownHostsFile=/run/known_hosts -o StrictHostKeyChecking=yes"

run_repo_build() {
    "$engine" run --rm \
        -v "$root:/src:ro" \
        -v "$packages_dir:/packages:ro" \
        -v "$repo:/repo" \
        -v "$key_file:/run/signing-key.asc:ro" \
        "${ssh_mounts[@]}" \
        -e REPO_SSH_COMMAND="$ssh_command" \
        -e REPO_PUBLISH="$publish" \
        -e REPO_REMOVE="${REPO_REMOVE:-}" \
        "$REPO_IMAGE" /bin/bash /src/packaging/scripts/repo-inside.sh
}

run_repo_build
[ -n "$publish" ] && echo "Published: $REPO_BASE_URL"
