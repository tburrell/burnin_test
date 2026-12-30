#!/usr/bin/env bash
# Fedora Workstation (RPM-based, not Atomic / rpm-ostree).
set -euo pipefail
if (( EUID != 0 )); then
    exec sudo -- bash "$0" "$@"
fi
source /etc/os-release
if [[ ${ID:-} != fedora ]] || [[ -e /run/ostree-booted ]]; then
    echo "This installer requires conventional RPM-based Fedora." >&2
    exit 1
fi

dnf install -y stress-ng stressapptest lm_sensors rasdaemon \
    smartmontools nvme-cli pciutils dmidecode numactl \
    tmux htop btop util-linux

# Best effort: these may be absent, built-in, or unsupported.
modprobe k10temp || echo "Note: k10temp could not be loaded." >&2
modprobe amd64_edac || echo "Note: AMD EDAC driver unavailable." >&2
systemctl enable --now rasdaemon.service || \
    echo "Note: rasdaemon not active; review kernel logs instead." >&2

echo "Done. Review sensor output before stress testing:"
sensors || true
