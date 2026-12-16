#!/bin/bash
# Defer KMS (apple_gmux, amdgpu, i915) inside initramfs until AFTER
# systemd-hibernate-resume.service has checked for an S4 hibernation image.
# Otherwise udev loads amdgpu + blanks gmux_backlight before S4 restore, which
# double-initialises the Polaris SMU and leaves the panel dark after resume.

check() { return 255; }   # included explicitly via 22-mbp-resume.conf
depends() { echo systemd udev-rules; return 0; }

installkernel() {
    hostonly='' instmods -o nvme apple_gmux amdgpu i915
}

install() {
    inst_simple "$moddir/50-mbp-initrd-defer-kms.conf" /etc/modprobe.d/50-mbp-initrd-defer-kms.conf
    inst_script "$moddir/mbp-initrd-kms.sh" /usr/lib/mbp-initrd-kms.sh
    inst_simple "$moddir/mbp-initrd-kms.service" "$systemdsystemunitdir/mbp-initrd-kms.service"
    inst_multiple modprobe
    $SYSTEMCTL -q --root "$initdir" enable mbp-initrd-kms.service
    # 74udev-rules copies host /etc/udev/rules.d/39-usbmuxd.rules into initramfs,
    # where user 'usbmux' does not exist in /etc/passwd and usbmuxd is absent.
    rm -f "$initdir/etc/udev/rules.d/39-usbmuxd.rules"
}
