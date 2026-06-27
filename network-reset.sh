#!/usr/bin/env bash
# Kali Network Reset - Monitor Mode Fixer
#
# Brings ALL wireless interfaces down/up for clean monitor mode on the external card (ASUS).
#
# Per current preference: when putting the ASUS into monitor mode, it is desired
# that the internal card also goes down to avoid interference.
#
# Usage:
#   ./network-reset.sh           # aggressive (downs everything) - current desired behavior
#   ./network-reset.sh --safe    # old safe mode (tries to leave internal card up)

#
# Uses temporary SUDO_ASKPASS so no password prompts.

set -euo pipefail

# Load central protected WiFi interface list (wlan0 etc. must stay up)
source "/home/will/bin/protected-interfaces.sh" 2>/dev/null || true

PASS="2482"

# --- Setup one-time non-interactive sudo (askpass wrapper) ---
ASKPASS=$(mktemp)
cat > "$ASKPASS" << 'EOP'
#!/bin/sh
echo "2482"
EOP
chmod 700 "$ASKPASS"

TMPBIN=$(mktemp -d)
cat > "$TMPBIN/sudo" << 'EOW'
#!/bin/sh
exec /usr/bin/sudo -A "$@"
EOW
chmod +x "$TMPBIN/sudo"

export PATH="$TMPBIN:$PATH"
export SUDO_ASKPASS="$ASKPASS"

cleanup() {
    rm -f "$ASKPASS" 2>/dev/null || true
    rm -rf "$TMPBIN" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# --- Helper functions ---
notify() {
    local msg="$1"
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -t 4500 "Network Reset" "$msg" --icon=network-wired 2>/dev/null || true
    fi
    echo "[*] $msg"
}

has_iface() {
    [[ -d "/sys/class/net/$1" ]]
}

# --- Main reset sequence ---

echo "=== Kali Network Reset (Monitor Mode) ==="
if [[ "${1:-}" == "--safe" ]]; then
    notify "Starting SAFE network reset (tries to leave some cards up)..."
    SAFE_MODE=true
else
    notify "Starting AGGRESSIVE network reset (all interfaces will be affected)..."
    SAFE_MODE=false
fi

# Prime credentials (uses our askpass wrapper)
sudo -v >/dev/null 2>&1 || true

# 1. Critical: kill processes that lock WiFi cards (wpa_supplicant, dhclient, etc.)
if $SAFE_MODE; then
    notify "Skipping global 'airmon-ng check kill' (safe mode)."
else
    notify "Stopping processes holding wireless interfaces (airmon-ng check kill)..."
    sudo airmon-ng check kill 2>/dev/null || true
fi

# 2. RF kill cycle (unblocks stubborn hardware)
# Note: this affects ALL radios including protected cards temporarily.
notify "Cycling RF kill switches (affects all cards briefly)..."
sudo rfkill block all 2>/dev/null || true
sleep 0.7
sudo rfkill unblock all 2>/dev/null || true

# 3. Bring interfaces DOWN
if $SAFE_MODE; then
    notify "Taking NON-PROTECTED network interfaces down (safe mode)..."
    while read -r iface; do
        [[ -z "$iface" || "$iface" == "lo" ]] && continue
        if is_protected "$iface" 2>/dev/null; then
            echo "    ⚡ PROTECTED (skipped): $iface"
            continue
        fi
        sudo ip link set "$iface" down 2>/dev/null || sudo ifconfig "$iface" down 2>/dev/null || true
        echo "    ↓ $iface"
    done < <(ls /sys/class/net 2>/dev/null || true)
else
    notify "Taking ALL network interfaces down..."
    while read -r iface; do
        [[ -z "$iface" || "$iface" == "lo" ]] && continue
        sudo ip link set "$iface" down 2>/dev/null || sudo ifconfig "$iface" down 2>/dev/null || true
        echo "    ↓ $iface"
    done < <(ls /sys/class/net 2>/dev/null || true)
fi

sleep 1.2

# 4. The big reset: restart NetworkManager
notify "Restarting NetworkManager service..."
sudo systemctl restart NetworkManager 2>/dev/null || true
sleep 3.5

# 5. Ensure networking stack is fully enabled
sudo nmcli networking on 2>/dev/null || true
sudo nmcli general reload 2>/dev/null || true

# 6. Selectively bring primary interfaces back UP (others will come up via NM)
# Always bring protected interfaces back up explicitly.
notify "Bringing primary + protected interfaces back online..."
for iface in wlan0 wlan1 wlan2 wlan3 eth0 eth1; do
    if has_iface "$iface"; then
        sudo ip link set "$iface" up 2>/dev/null || true
        echo "    ↑ $iface"
    fi
done

# Extra safety: explicitly ensure all protected interfaces are up
for p in "${PROTECTED_WIFI[@]}"; do
    if has_iface "$p"; then
        sudo ip link set "$p" up 2>/dev/null || true
    fi
done

sleep 2

# 7. Optional: restart wpa_supplicant if present (helps some cards)
if systemctl is-active --quiet wpa_supplicant 2>/dev/null; then
    sudo systemctl restart wpa_supplicant 2>/dev/null || true
fi

notify "✅ Network reset complete — ready for monitor mode."

echo
echo "All done. Use your ASUS/external card for monitor mode:"
echo "    sudo airmon-ng start <asus-iface>"
echo
echo "Re-run with --safe if you want the old behavior that tries to leave some cards up."

# Small pause so notification is visible even if launched from panel
sleep 1.5
