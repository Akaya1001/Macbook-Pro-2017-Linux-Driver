# shellcheck shell=bash
NAME=hibernate
DESC="0 W cold sleep via suspend-then-hibernate (s2idle draws ~14.5 W on Radeon Macs; S4 powers off after ${HIBERNATE_DELAY:-5min})"
DEFAULT=y
REQUIRES=suspend

comp_applicable() {
    is_model MacBookPro14,1 MacBookPro14,2 MacBookPro14,3 || { echo "only for MacBookPro14,x"; return 1; }
    uses_dracut || { echo "needs dracut (Ubuntu 26.04 default)"; return 1; }
    local fstype; fstype=$(findmnt -no FSTYPE / 2>/dev/null)
    [ "$fstype" = ext4 ] || { echo "root filesystem is '$fstype' (automatic swapfile resume requires ext4)"; return 1; }
    if [ -r /sys/kernel/security/lockdown ] && ! grep -q '\[none\]' /sys/kernel/security/lockdown; then
        echo "kernel lockdown is active (disable Secure Boot first)"; return 1
    fi
}

_swap_needed_mb() {
    local mem_kb mem_gb
    mem_kb=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)
    mem_gb=$(( (mem_kb + 1048575) / 1048576 ))
    echo $(( (mem_gb + 4) * 1024 ))
}

comp_install() {
    apt_install e2fsprogs polkitd
    local swapfile=/swap.img want_mb cur_mb=0 avail_mb swap_uuid swap_offset delay lid_action
    delay=${HIBERNATE_DELAY:-5min}
    if [ "$delay" = 0 ] || [ "$delay" = 0s ] || [ "$delay" = immediate ]; then
        lid_action=hibernate
    else
        lid_action=suspend-then-hibernate
    fi

    want_mb=$(_swap_needed_mb)
    if [ -f "$swapfile" ]; then
        cur_mb=$(( $(stat -c '%s' "$swapfile" 2>/dev/null || echo 0) / 1048576 ))
    fi

    if [ "$cur_mb" -lt "$want_mb" ]; then
        avail_mb=$(df -BM --output=avail / | tail -n1 | tr -dc '0-9')
        local add_mb=$(( want_mb - cur_mb ))
        [ "$avail_mb" -gt $(( add_mb + 8192 )) ] || die "not enough free disk space on / for a $((want_mb/1024)) GB /swap.img (available: $((avail_mb/1024)) GB)"
        info "sizing $swapfile to $((want_mb/1024)) GB for hibernation (was $((cur_mb/1024)) GB)..."
        if [ "$DRY_RUN" = 1 ]; then
            printf '     [dry-run] swapoff %s && dd if=/dev/zero of=%s bs=1M count=%s && mkswap && swapon\n' "$swapfile" "$swapfile" "$want_mb"
        else
            swapoff "$swapfile" 2>/dev/null || true
            rm -f "$swapfile"
            # Physical zero-fill guarantees contiguous non-sparse ext4 blocks for kernel swsusp.
            dd if=/dev/zero of="$swapfile" bs=1M count="$want_mb" conv=fsync status=progress || die "creating $swapfile failed"
            chmod 600 "$swapfile"
            mkswap "$swapfile" >/dev/null || die "mkswap $swapfile failed"
            swapon "$swapfile" || die "swapon $swapfile failed"
            if ! grep -qE "^[[:space:]]*$swapfile[[:space:]]" /etc/fstab 2>/dev/null; then
                cp -a /etc/fstab "$BACKUP_DIR/etc.fstab.pre-hibernate" 2>/dev/null || true
                printf '%s\tnone\tswap\tsw\t0\t0\n' "$swapfile" >> /etc/fstab
            fi
            ok "$swapfile active ($((want_mb/1024)) GB)"
        fi
    else
        info "$swapfile is already $((cur_mb/1024)) GB (>= $((want_mb/1024)) GB needed)"
        [ "$DRY_RUN" = 1 ] || swapon "$swapfile" 2>/dev/null || true
    fi

    if [ "$DRY_RUN" = 1 ]; then
        swap_uuid="<root-uuid>"
        swap_offset="<swap-physical-offset>"
    else
        swap_uuid=$(findmnt -no UUID -T "$swapfile")
        swap_offset=$(filefrag -v "$swapfile" | awk '$1 == "0:" { sub(/\.\.$/, "", $4); print $4; exit }')
        [[ -n $swap_uuid && $swap_offset =~ ^[0-9]+$ && $swap_offset -gt 0 ]] ||
            die "could not determine UUID ($swap_uuid) or physical offset ($swap_offset) of $swapfile"
        info "resume target: UUID=$swap_uuid resume_offset=$swap_offset"
    fi

    write_file "$NAME" /etc/default/grub.d/92-mbp-hibernate.cfg <<X
# MacBook Pro 2017: S4 hibernation resume location ($swapfile)
GRUB_CMDLINE_LINUX_DEFAULT="\$GRUB_CMDLINE_LINUX_DEFAULT resume=UUID=$swap_uuid resume_offset=$swap_offset"
X

    local m=/usr/lib/dracut/modules.d/94mbpresume
    install_file "$NAME" "$REPO/files/dracut/94mbpresume/module-setup.sh"               "$m/module-setup.sh" 755
    install_file "$NAME" "$REPO/files/dracut/94mbpresume/50-mbp-initrd-defer-kms.conf"  "$m/50-mbp-initrd-defer-kms.conf"
    install_file "$NAME" "$REPO/files/dracut/94mbpresume/mbp-initrd-kms.sh"             "$m/mbp-initrd-kms.sh" 755
    install_file "$NAME" "$REPO/files/dracut/94mbpresume/mbp-initrd-kms.service"        "$m/mbp-initrd-kms.service"

    write_file "$NAME" /etc/dracut.conf.d/22-mbp-resume.conf <<'X'
# Include systemd-hibernate-resume and defer early KMS until after the resume check
add_dracutmodules+=" resume mbpresume "
X

    install_file "$NAME" "$REPO/files/polkit/10-mbp-hibernate.rules" /etc/polkit-1/rules.d/10-mbp-hibernate.rules

    write_file "$NAME" /etc/systemd/sleep.conf.d/20-mbp-hibernate.conf <<X
# MacBook Pro 2017: s2idle draws ~14.5 W because S0 GPU/PCIe rails stay live.
# Enter s2idle briefly for instant wake, then hibernate (S4 = 0.0 W, completely cold).
[Sleep]
AllowSuspend=yes
AllowHibernation=yes
AllowSuspendThenHibernate=yes
MemorySleepMode=s2idle
HibernateMode=platform shutdown
HibernateDelaySec=$delay
X

    write_file "$NAME" /etc/systemd/logind.conf.d/20-mbp-hibernate-lid.conf <<X
# MacBook Pro 2017: lid close -> $lid_action (0 W cold standby in a bag)
[Login]
HandleLidSwitch=$lid_action
HandleLidSwitchExternalPower=$lid_action
HandleLidSwitchDocked=ignore
X

    run update-grub
    rebuild_initramfs
    run systemctl daemon-reload
    need_reboot
}

comp_check() {
    [ -f /etc/default/grub.d/92-mbp-hibernate.cfg ] &&
    [ -f /etc/dracut.conf.d/22-mbp-resume.conf ] &&
    [ -f /etc/systemd/sleep.conf.d/20-mbp-hibernate.conf ] &&
    [ -f /etc/systemd/logind.conf.d/20-mbp-hibernate-lid.conf ]
}

comp_uninstall() {
    UNINSTALL_UPDATE_GRUB=1
    UNINSTALL_REBUILD_INITRAMFS=1
    need_reboot
}
