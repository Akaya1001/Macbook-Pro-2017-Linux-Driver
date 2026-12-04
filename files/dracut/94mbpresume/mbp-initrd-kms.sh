#!/bin/sh
# Runs in initramfs only when NOT resuming from hibernation (on S4 resume,
# systemd-hibernate-resume already handed control back to the hibernated kernel).
if [ -e /sys/bus/pci/devices/0000:01:00.0 ]; then
    modprobe apple_gmux 2>/dev/null || true
    modprobe amdgpu 2>/dev/null || true
else
    modprobe i915 2>/dev/null || true
fi
exit 0
