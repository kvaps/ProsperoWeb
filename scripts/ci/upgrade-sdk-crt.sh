#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Upgrade the CRT of an installed ps5-payload-sdk so payloads run on
# firmware 14.0 and later.
#
# The pacbrew bundle (v0.41.1) ships a CRT whose kernel.c only knows
# firmware up to 13.60. On 14.0 the CRT's kernel_get_fw_version() switch
# hits `default: return -ENOSYS`, so every payload (the spawn broker and the
# WebProcess/NetworkProcess ELF) exits before main() and the browser never
# starts. ps5-payload-dev/sdk v0.45 added 14.00/14.10 and v0.50 added
# 14.20/14.22; this script takes the CRT objects from one of those releases
# and drops them over the installed bundle.
#
# 14.23, 14.40 and 14.42 were added after v0.50 and are in no release yet, so
# crt1.o (the only object that carries the firmware switch) can also be built
# from a pinned sdk commit. Drop PS5_SDK_CRT_COMMIT once a release has them.
#
#   scripts/ci/upgrade-sdk-crt.sh [--dry-run]
#
# Environment:
#   PS5_SDK_CRT_VERSION  sdk release tag to take the CRT from  (required, e.g. v0.50)
#   PS5_SDK_CRT_SHA256   sha256 of ps5-payload-sdk.zip         (optional)
#   PS5_SDK_CRT_COMMIT   full sdk commit to build crt1.o from  (optional; needs
#                        git, make, clang, lld and llvm-config)
#   PS5_PAYLOAD_SDK      install location                      (/opt/ps5-payload-sdk)
set -euo pipefail

DRY=0
[[ "${1:-}" == "--dry-run" ]] && DRY=1

VERSION="${PS5_SDK_CRT_VERSION:?PS5_SDK_CRT_VERSION is required}"
SHA256="${PS5_SDK_CRT_SHA256:-}"
COMMIT="${PS5_SDK_CRT_COMMIT:-}"
DEST="${PS5_PAYLOAD_SDK:-/opt/ps5-payload-sdk}"
LIB="${DEST}/target/lib"
REPO="https://github.com/ps5-payload-dev/sdk"
URL="${REPO}/releases/download/${VERSION}/ps5-payload-sdk.zip"

log() { printf '[sdk-crt] %s\n' "$*"; }
die() { printf '[sdk-crt] error: %s\n' "$*" >&2; exit 1; }

[[ -d "${LIB}" ]] || die "no SDK at ${DEST} (${LIB} missing); install the bundle first"
# A tag or branch can move; only a full commit id pins the source.
[[ -z "${COMMIT}" || "${COMMIT}" =~ ^[0-9a-f]{40}$ ]] \
    || die "PS5_SDK_CRT_COMMIT must be a full 40-digit commit id"

# install-ps5-sdk.sh leaves the SDK owned by root.
SUDO=()
[[ -w "${LIB}" ]] || SUDO=(sudo)

# CRT and libc/libc++ objects that carry (or must stay in lockstep with) the
# per-firmware kernel offsets compiled into the CRT.
FILES=(crt1.o crti.o crtn.o crtbegin.o crtbeginS.o crtend.o crtendS.o
       libc.a libc++.a libc++abi.a libc++experimental.a)

WORK="$(mktemp -d "${RUNNER_TEMP:-/tmp}/sdkcrt.XXXXXX")"
trap 'rm -rf -- "${WORK}"' EXIT

if (( DRY )); then
    log "would download ${URL} and replace ${#FILES[@]} files under ${LIB}"
    for f in "${FILES[@]}"; do
        log "  ${f}"
    done
    [[ -z "${COMMIT}" ]] || log "would then build crt1.o from ${REPO} at ${COMMIT} and replace it"
    exit 0
fi

log "downloading ${URL}"
curl -fsSL --retry 3 -o "${WORK}/sdk.zip" "${URL}"
if [[ -n "${SHA256}" ]]; then
    echo "${SHA256}  ${WORK}/sdk.zip" | sha256sum --check --quiet - \
        || die "checksum mismatch for ${VERSION} ps5-payload-sdk.zip"
fi
unzip -q "${WORK}/sdk.zip" -d "${WORK}/new"

NEW_LIB="$(find "${WORK}/new" -type d -path '*/target/lib' | head -1)"
[[ -d "${NEW_LIB}" ]] || die "unexpected zip layout: no target/lib directory"

for f in "${FILES[@]}"; do
    [[ -f "${NEW_LIB}/${f}" ]] || die "missing ${f} in ${VERSION} CRT"
done

if [[ -n "${COMMIT}" ]]; then
    log "building crt1.o from ${COMMIT}"
    git init -q "${WORK}/src"
    git -C "${WORK}/src" fetch -q --depth 1 "${REPO}" "${COMMIT}"
    git -C "${WORK}/src" checkout -q --detach FETCH_HEAD
    make -C "${WORK}/src/crt" crt1.o
    cp -f -- "${WORK}/src/crt/crt1.o" "${NEW_LIB}/crt1.o"
fi

for f in "${FILES[@]}"; do
    ${SUDO[@]+"${SUDO[@]}"} cp -f -- "${NEW_LIB}/${f}" "${LIB}/${f}"
    log "replaced ${f}"
done

log "CRT upgraded to ${VERSION}${COMMIT:+, crt1.o from ${COMMIT}}"
