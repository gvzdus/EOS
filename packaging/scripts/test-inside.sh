#!/bin/bash
# Installs, runs and removes the Akkudoktor-EOS package inside a test container.
#
# Started by packaging/test.sh. Expects the packages read-only at /packages. Without
# systemd in the container, the service command is run by hand with the unit's settings.
# REPO_URL: install from the published repository instead of the package file.
# UPGRADE (with REPO_URL): install the published version, then update to the package file.
set -euo pipefail

. /src/packaging/config.env

step() { echo "--- $*"; }
fail() { echo "FAILED: $*" >&2; exit 1; }

if command -v apt-get >/dev/null 2>&1; then
    format=deb
    export DEBIAN_FRONTEND=noninteractive
    apt-get -qq update >/dev/null
    apt-get -qq install -y curl >/dev/null
    install_pkg() { apt-get -qq install -y "$@" >/dev/null; }
    remove_pkg() { apt-get -qq remove -y "$PKG_NAME" >/dev/null; }
    purge_pkg() { apt-get -qq purge -y "$PKG_NAME" >/dev/null; }
    package=$(ls /packages/*_"$(dpkg --print-architecture)".deb)
else
    format=rpm
    command -v curl >/dev/null 2>&1 || dnf -q -y install curl >/dev/null
    command -v setpriv >/dev/null 2>&1 || dnf -q -y install util-linux >/dev/null
    command -v find >/dev/null 2>&1 || dnf -q -y install findutils >/dev/null
    install_pkg() { dnf -q -y install "$@" >/dev/null; }
    remove_pkg() { dnf -q -y remove "$PKG_NAME" >/dev/null; }
    purge_pkg() { :; }
    package=$(ls /packages/*."$(uname -m)".rpm)
fi
. /etc/os-release
echo "=== $PRETTY_NAME ($(uname -m)), $format, glibc $(getconf GNU_LIBC_VERSION | cut -d' ' -f2)"

start=$(date +%s)
if [ -n "${REPO_URL:-}" ]; then
    # Install the way users do: add the signed repository, install by name.
    step "install $PKG_NAME from $REPO_URL"
    if [ "$format" = deb ]; then
        install -d -m 0755 /etc/apt/keyrings
        curl -fsSL -o "/etc/apt/keyrings/$PKG_NAME.asc" "$REPO_URL/$PKG_NAME.asc"
        curl -fsSL -o "/etc/apt/sources.list.d/$PKG_NAME.sources" "$REPO_URL/$PKG_NAME.sources"
        apt-get -qq update >/dev/null
    else
        curl -fsSL -o "/etc/yum.repos.d/$PKG_NAME.repo" "$REPO_URL/$PKG_NAME.repo"
        dnf -q -y makecache --repo "$PKG_NAME" >/dev/null 2>&1 || true
    fi
    install_pkg "$PKG_NAME"
    if [ -n "${UPGRADE:-}" ]; then
        # Update the published version to the freshly built package.
        step "upgrade $(rpm -q "$PKG_NAME" 2>/dev/null || dpkg-query -W "$PKG_NAME") to $(basename "$package")"
        echo "# kept on upgrade" >> "/etc/$PKG_NAME/eos.env"
        install_pkg "$package"
        grep -q '# kept on upgrade' "/etc/$PKG_NAME/eos.env" || fail "eos.env overwritten on upgrade"
    else
        package=$PKG_NAME
    fi
else
    step "install $(basename "$package")"
    install_pkg "$package"
fi
echo "installed in $(( $(date +%s) - start )) s, $(du -sh "/opt/$PKG_NAME" | cut -f1) in /opt/$PKG_NAME"

step "check user, folders and files"
uid=$(id -u "$PKG_USER")
[ "$uid" -lt 1000 ] || fail "user $PKG_USER is no system user (UID $uid)"
[ "$(stat -c %U:%a "/etc/$PKG_NAME")" = "$PKG_USER:750" ] || fail "/etc/$PKG_NAME owner/mode"
[ "$(stat -c %U:%G:%a "/etc/$PKG_NAME/secrets.env")" = "$PKG_USER:$PKG_USER:600" ] || fail "secrets.env"
[ "$(stat -c %U:%a "/etc/$PKG_NAME/eos.env")" = "$PKG_USER:640" ] || fail "eos.env owner/mode"
grep -q '^EOS_SERVER__EOSDASH_SESSKEY=[0-9a-f]\{64\}$' "/etc/$PKG_NAME/secrets.env" || fail "session key"
[ -f "/usr/lib/systemd/system/$PKG_NAME.service" ] || fail "service unit missing"
pyc=$(find "/opt/$PKG_NAME" -name '*.pyc' | wc -l)
[ "$pyc" -gt 1000 ] || fail "byte code not compiled ($pyc files)"

step "run EOS as $PKG_USER with the settings of the service unit"
unit="/usr/lib/systemd/system/$PKG_NAME.service"
env_args=()
while IFS= read -r line; do
    for assignment in ${line#Environment=}; do env_args+=("$assignment"); done
done < <(grep '^Environment=' "$unit")
while IFS= read -r line; do env_args+=("$line"); done \
    < <(grep -h '^[A-Z]' "/etc/$PKG_NAME/eos.env" "/etc/$PKG_NAME/secrets.env" || true)
exec_start=$(sed -n 's/^ExecStart=//p' "$unit")
install -d -o "$PKG_USER" -g "$PKG_USER" "/var/cache/$PKG_NAME"
cd "/var/lib/$PKG_NAME"
# shellcheck disable=SC2086 # exec_start is a command line
setpriv --reuid="$PKG_USER" --regid="$PKG_USER" --init-groups \
    env -i PATH=/usr/bin:/bin "${env_args[@]}" $exec_start > /tmp/eos.log 2>&1 &
eos_pid=$!

ok=""
for _ in $(seq 1 120); do
    if curl -fsS http://127.0.0.1:8503/v1/health > /tmp/health.json 2>/dev/null; then ok=1; break; fi
    kill -0 "$eos_pid" 2>/dev/null || break
    sleep 2
done
[ -n "$ok" ] || { tail -40 /tmp/eos.log; fail "EOS did not answer /v1/health"; }
echo "EOS health: $(cat /tmp/health.json)"
for _ in $(seq 1 60); do
    curl -fsS -o /dev/null http://127.0.0.1:8504/ 2>/dev/null && break
    sleep 2
done
curl -fsS -o /dev/null http://127.0.0.1:8504/ || { tail -40 /tmp/eos.log; fail "EOSdash not reachable"; }
echo "EOSdash answers on 8504"
[ -f "/etc/$PKG_NAME/EOS.config.json" ] && echo "EOS wrote /etc/$PKG_NAME/EOS.config.json"
if ss -ltn 2>/dev/null | grep -q '0.0.0.0:850[34]'; then fail "EOS listens on all interfaces"; fi
grep -iE 'error|traceback' /tmp/eos.log | head -5 || true
kill "$eos_pid"; wait "$eos_pid" 2>/dev/null || true

step "reinstall keeps configuration"
echo "# local change" >> "/etc/$PKG_NAME/eos.env"
key_before=$(cat "/etc/$PKG_NAME/secrets.env")
if [ "$format" = deb ]; then
    apt-get -qq install -y --reinstall "$package" >/dev/null
else
    dnf -q -y reinstall "$package" >/dev/null
fi
# After UPGRADE the installed package is the local, unsigned build.
if [ "$format" = rpm ] && [ -n "${REPO_URL:-}" ] && [ -z "${UPGRADE:-}" ]; then
    rpm -q --qf '%{RSAHEADER:pgpsig}\n' "$PKG_NAME" | grep -qi "${REPO_KEY_FINGERPRINT: -16}" \
        || fail "package not signed with the repository key"
fi
grep -q '# local change' "/etc/$PKG_NAME/eos.env" || fail "eos.env overwritten"
[ "$(cat "/etc/$PKG_NAME/secrets.env")" = "$key_before" ] || fail "session key changed"

step "remove"
remove_pkg
[ ! -e "/opt/$PKG_NAME" ] || fail "/opt/$PKG_NAME left after removal"
[ -d "/var/lib/$PKG_NAME" ] || fail "data removed on plain removal"
if [ "$format" = deb ]; then
    step "purge"
    purge_pkg
    [ ! -e "/etc/$PKG_NAME" ] && [ ! -e "/var/lib/$PKG_NAME" ] || fail "purge left files"
fi
echo "=== PASSED: $PRETTY_NAME ($(uname -m))"
