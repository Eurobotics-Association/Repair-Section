#!/usr/bin/env bash
# Surface Ubuntu compatibility audit — Eurobotics Repair Section
# Read-only diagnostics; no installation, automatic suspend or disk mounting.
set -u
umask 077
export LC_ALL=C
if [[ ${1:-} == --help ]]; then echo "Usage: bash surface-ubuntu-compatibility.sh [--auto-only]"; exit 0; fi
auto=0
if [[ ${1:-} == --auto-only ]]; then auto=1; elif [[ $# -ne 0 ]]; then echo "Unknown argument"; exit 2; fi
if [[ ! -t 0 ]]; then auto=1; fi
report=$(mktemp "$PWD/surface-ubuntu-compatibility-$(date +%Y%m%d-%H%M%S)-XXXXXX.txt") || exit 1
log() { printf "%s\n" "$*" | tee -a "$report"; }
run() { log ""; log "=== $* ==="; if command -v "$1" >/dev/null 2>&1; then timeout 20s "$@" >>"$report" 2>&1; local rc=$?; log "Command exit: $rc (0 = collected, not necessarily functional)"; else log "UNAVAILABLE: $1"; fi; }
declare -a results=()
finish() { log ""; log "=== MANUAL RESULTS ==="; printf "%s\n" "${results[@]}" | tee -a "$report"; log "Report: $report"; log "Review/redact before sharing. Live-session files disappear on reboot unless copied to separate storage."; }
trap 'finish; exit 130' INT
trap 'finish; exit 143' TERM
ask() {
  local name=$1 instruction=$2 priority=$3 answer note status
  log ""; log "[$priority] $name"; log "$instruction"
  if (( auto )); then results+=("$priority | $name | NOT TESTED"); return; fi
  while true; do
    printf "Result: [o] OK / [p] partial / [k] KO / [n] not tested / [a] not applicable / [q] finish: "
    if ! IFS= read -r answer; then auto=1; results+=("$priority | $name | NOT TESTED"); return; fi
    case "$answer" in
      o|O) status=OK;; p|P) status=PARTIAL;; k|K) status=KO;; n|N) status="NOT TESTED";; a|A) status="N/A";; q|Q) results+=("$priority | $name | NOT TESTED"); finish; exit 0;; *) continue;;
    esac
    printf "Optional observation (no passwords, SSIDs, SIM IDs or personal data): "; IFS= read -r note || note=""
    results+=("$priority | $name | $status | $note"); log "Recorded: $status"; return
  done
}
log "Surface Ubuntu compatibility audit v1.0 — $(date -Is)"
log "Run as your desktop user. No package installation, disk mounting, firmware changes or automatic network tests."
log "Use a spare USB keyboard/mouse. Never unplug the Live USB while running."
for f in sys_vendor product_name product_version product_sku bios_version; do
  p="/sys/class/dmi/id/$f"; [[ -r $p ]] && log "$f: $(cat "$p")";
done
run cat /etc/os-release
run uname -r
run lscpu
run free -h
run lspci -nnk
run lsusb
run lsusb -t
run lsmod
run rfkill list
run nmcli -t -f DEVICE,TYPE,STATE device status
run mmcli -L
run mokutil --sb-state
run cat /sys/power/mem_sleep
run ls -l /dev/kvm
run lsblk -e 7 -o NAME,TYPE,SIZE,TRAN,RO,FSTYPE
run findmnt -n -o SOURCE,FSTYPE /
run ls -l /dev/dri /dev/input /dev/video*
run cat /proc/bus/input/devices
run wpctl status
run v4l2-ctl --list-devices
run libcamera-hello --list-cameras
run sensors
run boltctl domains
run apt-cache policy linux-firmware
power_snapshot() {
  log "=== Battery / power snapshot ==="
  local d f
  for d in /sys/class/power_supply/*; do
    [[ -d $d ]] || continue; log "$(basename "$d")"
    for f in type status online capacity energy_now energy_full power_now voltage_now; do [[ -r "$d/$f" ]] && log "$f: $(cat "$d/$f")"; done
  done
}
thermal_snapshot() {
  log "=== Thermal snapshot (millidegrees C) ==="
  local d
  for d in /sys/class/thermal/thermal_zone*; do [[ -r "$d/temp" ]] && log "$(basename "$d") $(cat "$d/type" 2>/dev/null): $(cat "$d/temp")"; done
}
kernel_log() {
  log "=== Relevant kernel messages ==="
  local raw
  if raw=$(dmesg 2>&1); then :; elif command -v sudo >/dev/null && raw=$(sudo -n dmesg 2>&1); then :; else log "Kernel log unavailable; optionally run sudo -v before a new audit."; return; fi
  printf "%s\n" "$raw" | grep -Ei "ath12k|wcn7850|firmware|surface|ssam|thermal|battery|iwlwifi|suspend|resume|ipu6|thunderbolt|wwan" >>"$report" || true
}
power_snapshot; thermal_snapshot; kernel_log
ask "Type Cover keyboard" "Type letters, numbers, function keys and backlight controls in a text editor. Use the Surface keyboard, not the spare." CRITICAL
ask "Touchpad" "Move pointer, click, right-click, scroll with two fingers; test gestures in desktop." CRITICAL
ask "Touchscreen" "Tap, drag and pinch in a graphical application; check edge accuracy." NORMAL
ask "Surface Pen" "Draw, test pressure, eraser and buttons if available." NORMAL
ask "Display" "Check native resolution, brightness adjustment and 120 Hz option in Settings > Displays." NORMAL
ask "Internal Wi-Fi" "Disconnect Ethernet and USB Wi-Fi only (not the boot drive). Connect using internal Wi-Fi, open a trusted site, reconnect; do not record SSID or password." CRITICAL
ask "Wi-Fi 7 / 6 GHz" "If a compatible access point is available, check negotiated link in network settings or iw dev; otherwise mark not tested." NORMAL
ask "5G / eSIM" "If a provisioned SIM/eSIM is available, disconnect Wi-Fi and Ethernet and test mobile data. Do not change subscription or record SIM IDs." NORMAL
ask "Bluetooth" "Pair a spare mouse or headset, verify input/audio, then optionally unpair." NORMAL
ask "Ethernet" "Connect a USB-C Ethernet adapter and test a trusted site." NORMAL
ask "Battery indicator" "Compare desktop charge percentage with expected battery level; check that readings update." CRITICAL
power_snapshot
ask "Charging / unplugging" "Disconnect only the charger briefly, verify battery mode, reconnect and verify charging. Do not do this if power is low." CRITICAL
power_snapshot
ask "Thermal management" "Use ordinary desktop applications for several minutes. Observe temperature, fan response and abnormal heating; stop if overheating. No stress test is launched." CRITICAL
thermal_snapshot
ask "Speakers" "Play a local sound at a moderate level; check both channels." NORMAL
ask "Microphone" "Use sound settings input meter or a local recording; do not share recordings." NORMAL
ask "Front camera" "Open a local camera application, verify front image; skip if no application is available." NORMAL
ask "Rear camera" "Switch to rear camera and verify image." NORMAL
ask "USB-C ports" "Test each available port with a spare peripheral; never remove or move the Live USB." NORMAL
ask "External monitor / dock" "Connect a spare display/dock, test detection and extended desktop." NORMAL
ask "Rotation / sensors" "Rotate tablet and check orientation, auto brightness if available, and tablet mode." NORMAL
ask "Power and volume buttons" "Test volume buttons and screen lock; do not hold power or force shutdown." NORMAL
ask "Suspend / resume" "OPTIONAL: save/copy the current report to separate storage first; ensure battery is charged. Manually suspend via desktop menu, wait briefly, wake and check keyboard, Wi-Fi and display. Skip if recovery risk is unacceptable." CRITICAL
power_snapshot; thermal_snapshot; kernel_log
ask "KVM virtualization" "Check /dev/kvm and access as desktop user. If a VM tool is already available, optionally boot a disposable VM; node presence alone is not functional proof." NORMAL
log "Shutdown/reboot must be tested separately after copying the report; not executed by this script."
results+=("CRITICAL | Shutdown/reboot | NOT TESTED (test separately)")
finish
log "No compatibility score is inferred from device detection. Any critical KO/partial/untested requires investigation before replacing Windows."
