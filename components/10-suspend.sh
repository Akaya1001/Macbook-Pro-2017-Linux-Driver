# shellcheck shell=bash
NAME=suspend
DESC="Lid close = sleep that wakes cleanly (s2idle, PCI power pinning, disable phantom ACPI wakeups)"
DEFAULT=y
comp_applicable() { is_model MacBookPro14,1 MacBookPro14,2 MacBookPro14,3 || { echo "only for MacBookPro14,x"; return 1; }; }
comp_install() {
    write_file "$NAME" /etc/systemd/sleep.conf.d/10-mbp-s2idle.conf <<'X'
# MacBook Pro 2017: S3 "deep" never resumes -> use s2idle (combine with 'hibernate' for 0 W sleep)
[Sleep]
MemorySleepMode=s2idle
X
    install_file "$NAME" "$REPO/files/udev/90-mbp-pm.rules" /etc/udev/rules.d/90-mbp-pm.rules
    install_file "$NAME" "$REPO/files/sbin/mbp-acpi-wakeup" /usr/local/sbin/mbp-acpi-wakeup 755
    install_file "$NAME" "$REPO/files/systemd/mbp-acpi-wakeup.service" /etc/systemd/system/mbp-acpi-wakeup.service
    install_file "$NAME" "$REPO/files/system-sleep/mbp-sleep-pm" /usr/lib/systemd/system-sleep/mbp-sleep-pm 755
    write_file "$NAME" /etc/systemd/logind.conf.d/10-mbp-lid.conf <<'X'
# MacBook Pro 2017: close the lid -> suspend (overridden by 20-mbp-hibernate-lid.conf when 'hibernate' is installed)
[Login]
HandleLidSwitch=suspend
HandleLidSwitchExternalPower=suspend
HandleLidSwitchDocked=ignore
X
    run systemctl daemon-reload
    run systemctl enable --now mbp-acpi-wakeup.service
    run udevadm control --reload
    run udevadm trigger --subsystem-match=pci
    need_reboot
}
comp_check() {
    [ -f /etc/systemd/sleep.conf.d/10-mbp-s2idle.conf ] &&
    [ -f /etc/udev/rules.d/90-mbp-pm.rules ] &&
    [ -x /usr/local/sbin/mbp-acpi-wakeup ] &&
    [ -x /usr/lib/systemd/system-sleep/mbp-sleep-pm ]
}
comp_uninstall() {
    run systemctl disable mbp-acpi-wakeup.service 2>/dev/null || true
    run udevadm control --reload
    need_reboot
}
