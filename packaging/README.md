# Linux packages (.deb and .rpm)

Builds Akkudoktor-EOS as `.deb` and `.rpm` packages for 64-bit Linux (x86_64 and arm64)
with glibc 2.28 or newer: Debian 12/13, Ubuntu 22.04 and later, Raspberry Pi OS 64-bit,
RHEL/AlmaLinux/Rocky 8–10, Fedora and Amazon Linux 2023. Not supported: 32-bit ARM
(armhf; numpy, scipy, pandas and numba have no packages for it) and Amazon Linux 2
(glibc 2.26; the package manager refuses the package).

The package ships its own Python (python-build-standalone, installed with uv) and a
virtual environment built from `uv.lock`, so it does not depend on the Python of the
distribution and runs the same Python and dependency versions as the Docker image.

## Layout on the target

| Path | Content |
|---|---|
| `/opt/akkudoktor-eos/` | Python and virtual environment (byte code compiled on installation) |
| `/usr/lib/systemd/system/akkudoktor-eos.service` | Service, runs as system user `eos` |
| `/etc/akkudoktor-eos/eos.env` | Environment of the service, kept on updates |
| `/etc/akkudoktor-eos/secrets.env` | EOSdash session key, generated on installation |
| `/etc/akkudoktor-eos/EOS.config.json` | EOS configuration, written by EOS and EOSdash |
| `/var/lib/akkudoktor-eos/` | Data (database, cache, output) |
| `/var/cache/akkudoktor-eos/` | numba and matplotlib caches |

EOS (port 8503) and EOSdash (port 8504) listen on 127.0.0.1 only.

On a `.deb` system the service is enabled and started on installation; on an `.rpm`
system start it with `systemctl enable --now akkudoktor-eos`. Removing the package keeps
configuration and data; `apt purge` deletes them.

## Build and test

Needs Docker (or Podman, `CONTAINER_ENGINE=podman`) and python3 ≥ 3.11 on the build host.

```bash
packaging/build.sh amd64 arm64     # packages in dist/packages/
packaging/test.sh                  # install, run and remove in all target distributions
PLATFORM=linux/amd64 packaging/test.sh debian:12
```

The build runs in `almalinux:8` (glibc 2.28), so the packages run on all targets.
Building for the other architecture works with emulation, but takes much longer.

## Installation from the repository

Debian, Ubuntu, Raspberry Pi OS:

```bash
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL -o /etc/apt/keyrings/akkudoktor-eos.asc <REPO_BASE_URL>/akkudoktor-eos.asc
sudo curl -fsSL -o /etc/apt/sources.list.d/akkudoktor-eos.sources <REPO_BASE_URL>/akkudoktor-eos.sources
sudo apt update && sudo apt install akkudoktor-eos
```

RHEL, AlmaLinux, Rocky, Fedora, Amazon Linux 2023:

```bash
sudo curl -fsSL -o /etc/yum.repos.d/akkudoktor-eos.repo <REPO_BASE_URL>/akkudoktor-eos.repo
sudo dnf install akkudoktor-eos
sudo systemctl enable --now akkudoktor-eos
```

`<REPO_BASE_URL>` is set in `config.env`. The repository and the `.rpm` packages are
signed; dnf asks once to import the key.

## Publish

```bash
REPO_SIGNING_KEY_FILE=~/signing-key.asc REPO_SSH_KEY=~/.ssh/deploy-key packaging/repo.sh --publish
```

`repo.sh` fetches the published repository, adds the packages from `dist/packages/`, keeps
the newest `REPO_KEEP_VERSIONS` per architecture, signs the `.rpm` packages and the
metadata and uploads the result with rsync. The SSH key only needs to write to the
repository folder (e.g. `rrsync` on the server).

## Settings

`config.env` holds everything that differs between a test repository and the official
one: package name, system user, maintainer, repository URL and the versions of Python, uv
and nfpm. Moving the repository is a change of this file only.
