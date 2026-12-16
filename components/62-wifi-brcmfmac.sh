# shellcheck shell=bash
NAME=wifi-brcmfmac
DESC="Wi-Fi (BCM43602): DKMS brcmfmac fix for >= 7.0.0-48 Intel VT-d IOMMU DMAR Read fault & firmware hang"
DEFAULT=y
PKG=brcmfmac-apple
PKGVER=0.1

comp_applicable() {
    lspci -nn 2>/dev/null | grep -c '14e4:43ba' >/dev/null || { echo "no BCM43602 Wi-Fi (14e4:43ba)"; return 1; }
    is_ubuntu || { echo "needs Ubuntu (builds against the matching Ubuntu linux-source package)"; return 1; }
    [[ $KVER == 7.0.0-* ]] || { echo "patches target the 7.0 kernel series (running $KVER)"; return 1; }
}

_reload_brcmfmac_live() {
    [ "$DRY_RUN" = 1 ] && { printf '     [dry-run] live reload brcmfmac + PCIe rescan 0000:03:00.0\n'; return 0; }
    info "reloading patched brcmfmac live (without reboot)"
    command -v nmcli >/dev/null 2>&1 && nmcli radio wifi off 2>/dev/null || true
    ip link set wlp3s0 down 2>/dev/null || true

    modprobe -r brcmfmac_wcc brcmfmac_bca brcmfmac_cyw brcmfmac 2>/dev/null || true

    # Full PCIe endpoint remove + rescan ensures a wedged BCM43602 DMA/ARM core
    # recovers cleanly without requiring a cold reboot.
    if [ -e /sys/bus/pci/devices/0000:03:00.0/remove ]; then
        echo 1 > /sys/bus/pci/devices/0000:03:00.0/remove 2>/dev/null || true
        sleep 0.5
        modprobe -r brcmfmac_wcc brcmfmac_bca brcmfmac_cyw brcmfmac 2>/dev/null || true
        echo 1 > /sys/bus/pci/rescan 2>/dev/null || true
        sleep 1
    fi

    modprobe brcmfmac || { warn "live modprobe brcmfmac failed – please reboot"; need_reboot; return 0; }
    command -v nmcli >/dev/null 2>&1 && nmcli radio wifi on 2>/dev/null || true
    ok "patched brcmfmac loaded live"
}

comp_install() {
    apt_install dkms build-essential "linux-headers-$KVER"
    dkms_install_pkg "$NAME" "$PKG" "$PKGVER" "$REPO/drivers/brcmfmac-apple" running+newest
    record_path "$NAME" /var/cache/brcmfmac-apple
    run depmod -a "$KVER"
    if [ "$DRY_RUN" != 1 ]; then
        local p
        p=$(modinfo -k "$KVER" -n brcmfmac 2>/dev/null || true)
        case "$p" in
            */updates/dkms/*) ok "depmod resolves brcmfmac -> $p" ;;
            *) die "brcmfmac did not resolve to /updates/dkms (got: ${p:-none})" ;;
        esac
    fi
    _reload_brcmfmac_live
}

comp_check() {
    dkms status "$PKG/$PKGVER" 2>/dev/null | grep -c "$KVER.*installed" >/dev/null &&
    [[ $(modinfo -k "$KVER" -n brcmfmac 2>/dev/null) == */updates/dkms/* ]]
}

comp_uninstall() {
    dkms_remove_pkg "$PKG" "$PKGVER"
    run depmod -a "$KVER"
    need_reboot
}
