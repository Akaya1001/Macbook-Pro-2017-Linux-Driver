# shellcheck shell=bash
NAME=boot-clean
DESC="Fix boot errors: SSSD socket dependency failures when unconfigured, /etc/bluetooth mode & unit permissions"
DEFAULT=y

SSSD_SOCKETS=(
    sssd-nss.socket
    sssd-autofs.socket
    sssd-pac.socket
    sssd-pam.socket
    sssd-ssh.socket
    sssd-sudo.socket
)

comp_applicable() {
    is_ubuntu || { echo "Ubuntu-specific systemd boot cleanups"; return 1; }
}

comp_install() {
    local s
    # 1) Prevent "[DEPEND] Dependency failed for SSSD ... responder socket" at boot
    #    when sssd-common is installed without /etc/sssd/sssd.conf.
    for s in "${SSSD_SOCKETS[@]}"; do
        if [ -f "/usr/lib/systemd/system/$s" ]; then
            write_file "$NAME" "/etc/systemd/system/${s}.d/mbp-condition.conf" <<'X'
# Match sssd.service start conditions so unconfigured SSSD skips cleanly
# instead of failing with "[DEPEND] Dependency failed" during boot.
[Unit]
ConditionPathExists=|/etc/sssd/sssd.conf
ConditionDirectoryNotEmpty=|/etc/sssd/conf.d
X
        fi
    done

    # 2) Match bluetooth.service ConfigurationDirectoryMode=0555 on /etc/bluetooth
    if [ -d /etc/bluetooth ] && [ "$(stat -c '%a' /etc/bluetooth 2>/dev/null)" != "555" ]; then
        run chmod 0555 /etc/bluetooth
        ok "set /etc/bluetooth mode to 0555 (matches bluetooth.service)"
    fi

    # 3) Clear executable bit on Cisco Secure Client vpnagentd.service if present
    if [ -f /usr/lib/systemd/system/vpnagentd.service ] && [ -x /usr/lib/systemd/system/vpnagentd.service ]; then
        run chmod 0644 /usr/lib/systemd/system/vpnagentd.service
        ok "cleared executable permission on /usr/lib/systemd/system/vpnagentd.service"
    fi

    run systemctl daemon-reload
}

comp_check() {
    if [ -f /usr/lib/systemd/system/sssd-nss.socket ]; then
        [ -f /etc/systemd/system/sssd-nss.socket.d/mbp-condition.conf ] || return 1
    fi
    if [ -d /etc/bluetooth ]; then
        [ "$(stat -c '%a' /etc/bluetooth 2>/dev/null)" = "555" ] || return 1
    fi
    return 0
}

comp_uninstall() {
    [ -d /etc/bluetooth ] && run chmod 0755 /etc/bluetooth || true
    run systemctl daemon-reload
}
