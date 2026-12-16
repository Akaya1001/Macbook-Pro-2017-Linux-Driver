#!/bin/bash
# Build brcmfmac.ko (+ brcmfmac-{wcc,cyw,bca}.ko) for ONE Ubuntu 7.0 kernel ABI
# out of tree, applying BCM43602 Intel VT-d IOMMU DMA fixes in msgbuf.c.
#
#   usage: dkms-build.sh <kernelver> [kernel_build_dir]      (DKMS: MAKE[0])
#          dkms-build.sh --clean
#
# Source lookup order (strictly matched by "<x.y.z>-<ABI>."):
#   1. vendored   ./ksrc/<x.y.z>-<ABI>.*            (7.0.0-48.48 ships in this package)
#   2. cache      $CACHE_DIR/<x.y.z>-<ABI>.*
#   3. installed  linux-source-<x.y.z> / linux-hwe-*-source-<x.y.z> at that version
#   4. download   apt-get download of that package/version (apt-verified), if allowed
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$HERE"
log() { echo "[brcmfmac-apple] $*"; }
die() { echo "[brcmfmac-apple] ERROR: $*" >&2; exit 1; }

if [[ ${1:-} == --clean ]]; then rm -rf "$HERE/build" "$HERE/ksrc-work"; exit 0; fi

KVER=${1:?usage: dkms-build.sh <kernelver> [kernel_build_dir]}
KBUILD=${2:-/lib/modules/$KVER/build}
# shellcheck source=build.conf
. "$HERE/build.conf"
CACHE_DIR=${BRCMFMAC_CACHE_DIR:-$CACHE_DIR}
ALLOW_APT_DOWNLOAD=${BRCMFMAC_ALLOW_APT_DOWNLOAD:-$ALLOW_APT_DOWNLOAD}

[[ $KVER =~ ^([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)-(.+)$ ]] ||
    die "'$KVER' is not an Ubuntu <x.y.z>-<ABI>-<flavour> kernel; no matching source can be determined"
BASE=${BASH_REMATCH[1]}
ABI=${BASH_REMATCH[2]}
WANT="$BASE-$ABI."
[[ -f $KBUILD/.config && -f $KBUILD/Module.symvers ]] || die "kernel build dir $KBUILD incomplete (install linux-headers-$KVER)"
grep -Eq '^CONFIG_BRCMFMAC=[ym]' "$KBUILD/.config" || die "CONFIG_BRCMFMAC not enabled in $KVER"

REQ_FILES=(
    drivers/net/wireless/broadcom/brcm80211/brcmfmac/Makefile
    drivers/net/wireless/broadcom/brcm80211/brcmfmac/msgbuf.c
    drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c
    drivers/net/wireless/broadcom/brcm80211/brcmfmac/wcc/Makefile
    drivers/net/wireless/broadcom/brcm80211/brcmfmac/cyw/Makefile
    drivers/net/wireless/broadcom/brcm80211/brcmfmac/bca/Makefile
    drivers/net/wireless/broadcom/brcm80211/include/brcmu_wifi.h
    include/linux/brcmphy.h
)
TAR_GLOBS=(
    '*/drivers/net/wireless/broadcom/brcm80211/brcmfmac/*'
    '*/drivers/net/wireless/broadcom/brcm80211/include/*'
    '*/include/linux/brcmphy.h'
)

SRC=$HERE/ksrc-work
rm -rf "$SRC" "$HERE/build"
mkdir -p "$SRC"

subset_ok() {
    local f
    for f in "${REQ_FILES[@]}"; do [[ -f $1/$f ]] || return 1; done
    [[ -f $1/SHA256SUMS ]] && (cd "$1" && sha256sum --quiet -c SHA256SUMS >/dev/null 2>&1)
}
untar_subset() {
    local f
    tar -xjf "$1" -C "$SRC" --strip-components=1 --wildcards "${TAR_GLOBS[@]}"
    for f in "${REQ_FILES[@]}"; do [[ -f $SRC/$f ]] || die "kernel source tarball lacks $f"; done
}
seal_and_cache() {
    (cd "$SRC" && find drivers include -type f | sort | xargs sha256sum > SHA256SUMS)
    printf '%s\n' "$2" > "$SRC/ORIGIN"
    if mkdir -p "$CACHE_DIR" 2>/dev/null && [[ -w $CACHE_DIR ]]; then
        rm -rf "${CACHE_DIR:?}/$1.tmp" && cp -a "$SRC" "$CACHE_DIR/$1.tmp" &&
            rm -rf "${CACHE_DIR:?}/$1" && mv "$CACHE_DIR/$1.tmp" "$CACHE_DIR/$1" &&
            log "cached source subset in $CACHE_DIR/$1"
    fi
}

SRCVER="" ORIGIN=""
for d in "$HERE"/ksrc/"$WANT"* "$CACHE_DIR"/"$WANT"*; do
    [[ -d $d && $d != *.tmp ]] || continue
    if subset_ok "$d"; then
        cp -a "$d/." "$SRC/"
        SRCVER=$(basename "$d"); ORIGIN="subset $d"
        break
    fi
    log "ignoring incomplete/corrupt source subset $d"
done

if [[ -z $SRCVER ]]; then
    while read -r pkg ver st; do
        [[ $st == ii && $ver == "$WANT"* ]] || continue
        tb=$(dpkg -L "$pkg" | grep -E '\.tar\.bz2$' | while read -r f; do [[ -f $f && ! -L $f ]] && echo "$f"; done | head -n1 || true)
        [[ -n $tb ]] || continue
        log "extracting brcm80211 subset from $tb ($pkg $ver)"
        untar_subset "$tb"
        SRCVER=$ver; ORIGIN="installed package $pkg $ver ($tb)"
        seal_and_cache "$SRCVER" "$ORIGIN"
        break
    done < <(dpkg-query -W -f '${Package} ${Version} ${db:Status-Abbrev}\n' \
                 "linux-source-$BASE" "linux-hwe-*-source-$BASE" 2>/dev/null || true)
fi

if [[ -z $SRCVER && $ALLOW_APT_DOWNLOAD == yes ]]; then
    for pkg in $(apt-cache pkgnames 2>/dev/null | grep -E "^linux(-hwe-[0-9.]+)?-source-${BASE//./\\.}\$" || true); do
        ver=$(apt-cache madison "$pkg" 2>/dev/null | awk -F' *\\| *' -v w="$WANT" 'index($2, w) == 1 && !v { v = $2 } END { print v }' || true)
        [[ -n $ver ]] || continue
        dl=$(mktemp -d "${TMPDIR:-/tmp}/brcmfmac-src.XXXXXX")
        chmod 755 "$dl"
        log "downloading $pkg=$ver (once per kernel ABI, ~190 MB)"
        if (cd "$dl" && apt-get -q download "$pkg=$ver"); then
            deb=$(ls "$dl"/*.deb)
            member=$(dpkg-deb -c "$deb" | awk '$1 ~ /^-/ && $6 ~ /^\.\/usr\/src\/.*\.tar\.bz2$/ && !m { m = $6 } END { print m }' || true)
            [[ -n $member ]] || die "no source tarball inside $deb"
            dpkg-deb --fsys-tarfile "$deb" | tar -xOf - "$member" | untar_subset -
            SRCVER=$ver; ORIGIN="apt-get download $pkg=$ver ($(sha256sum "$deb" | cut -d' ' -f1))"
            seal_and_cache "$SRCVER" "$ORIGIN"
        fi
        rm -rf "$dl"
        [[ -n $SRCVER ]] && break
    done
fi
[[ -n $SRCVER ]] || die "no Ubuntu kernel source for ABI $WANT* found. Install it and rebuild:
    sudo apt install linux-source-$BASE   # must be version ${WANT}*
    sudo dkms install brcmfmac-apple/<version> -k $KVER"

cmp -s "$SRC/include/linux/brcmphy.h" "$KBUILD/include/linux/brcmphy.h" ||
    die "include/linux/brcmphy.h of source $SRCVER differs from $KBUILD - wrong source for $KVER"
log "kernel $KVER, brcmfmac source $SRCVER [$ORIGIN]"

B=$HERE/build
mkdir -p "$B"
cp -a "$SRC/drivers/net/wireless/broadcom/brcm80211/include" "$B/include"
cp -a "$SRC/drivers/net/wireless/broadcom/brcm80211/brcmfmac" "$B/brcmfmac"

for p in "$HERE"/patches/*.patch; do
    log "applying $(basename "$p")"
    patch -d "$B" -p1 -F0 -N --no-backup-if-mismatch -s < "$p" ||
        die "$(basename "$p") does not apply cleanly to $SRCVER - needs porting for this kernel"
done

CCARG=()
cc=$(sed -n 's/^CONFIG_CC_VERSION_TEXT="\([^ ]*\) .*/\1/p' "$KBUILD/.config")
[[ -n $cc ]] && command -v "$cc" >/dev/null && CCARG=(CC="$cc")

log "make -C $KBUILD ${CCARG[*]} M=$B/brcmfmac modules"
make -C "$KBUILD" "${CCARG[@]}" M="$B/brcmfmac" -j"$(nproc)" modules

for ko in "$B/brcmfmac/brcmfmac.ko" \
          "$B/brcmfmac/wcc/brcmfmac-wcc.ko" \
          "$B/brcmfmac/cyw/brcmfmac-cyw.ko" \
          "$B/brcmfmac/bca/brcmfmac-bca.ko"; do
    [[ -f $ko ]] || die "expected module not built: $ko"
    vm=$(modinfo -F vermagic "$ko")
    [[ ${vm%% *} == "$KVER" ]] || die "vermagic '$vm' of $ko does not match $KVER"
done

KO=$B/brcmfmac/brcmfmac.ko
modinfo -F alias "$KO" | grep -qE '^pci:v000014E4d000043BA' || die "BCM43602 PCI alias missing from $KO"

{
    echo "kernel=$KVER"
    echo "brcmfmac_source=$SRCVER"
    echo "brcmfmac_source_origin=$ORIGIN"
    echo "patches=$(cd "$HERE/patches" && ls ./*.patch | xargs -n1 basename | tr '\n' ' ')"
    echo "vermagic=$(modinfo -F vermagic "$KO")"
    echo "sha256=$(sha256sum "$KO" | cut -d' ' -f1)"
} | tee "$B/BUILDINFO"
log "OK: $KO (+ wcc/cyw/bca)"
