#!/usr/bin/env bash
# collect-nuc9.sh v2: collects Intel NUC9i9QNX hardware data for the hackintosh EFI audit.
#
# BEFORE YOU RUN
#   1. Connect Ethernet (the script installs tools from the internet), ALL THREE monitors the
#      way you use them, and write down which monitor is in which socket (HDMI, left/right
#      Thunderbolt, and which USB port the DisplayLink adapter/dock uses). Also your usual
#      keyboard, mouse and USB/Thunderbolt devices.
#      The two DisplayLink monitors stay dark in Linux (Ubuntu has no DisplayLink driver);
#      that is expected. The script still records the DisplayLink hardware and its USB port. Note which port each one is
#      in (that, plus the Ubuntu stick's port, anchors the USB port map). No extra sticks needed.
#   2. Boot the Ubuntu 24.04 live USB from the NUC boot menu (F10), NOT through OpenCore,
#      so the ACPI tables are the firmware's own. Pick "Try Ubuntu".
#   3. Run:   sudo bash collect-nuc9.sh
#      About 15 minutes. The fans run loud for ~4 minutes (CPU load test and 7-Zip
#      benchmark), and the screen may blink when the display connectors are re-probed.
#      Optional: for the complete EFI memory map, press "e" on the Ubuntu boot menu entry,
#      add efi=debug after "quiet splash", and boot with F10.
#   4. Two files land on the Desktop:
#        nuc9-hardware-<date>.txt   readable list of every device: IDs, drivers, OpenCore paths
#        nuc9-data-<date>.tar.gz    everything (private: contains serials and MACs)
#      The live session lives in RAM, so copy both off (USB stick, cloud) before you reboot.
#
# OPTIONAL sleep test, after the main run (a failed resume needs a hard power-off):
#        sudo bash collect-nuc9.sh --sleeptest devices   # usual devices attached
#        sudo bash collect-nuc9.sh --sleeptest bare      # USB-C/Thunderbolt unplugged
#
# OPTIONAL display test, after the main run. With all three monitors connected the main run
# already maps each socket to its connector; use this only to check a socket you could not
# fill, or a different cable/adapter, by moving one monitor and running once per output:
#        sudo bash collect-nuc9.sh --displaytest hdmi
#        sudo bash collect-nuc9.sh --displaytest tb-left       # via USB-C/DP cable or adapter
#        sudo bash collect-nuc9.sh --displaytest tb-right
#
# Nothing is written to the internal disks. Tools install only into the live session (RAM).
# Output is unfiltered: serial numbers, UUIDs and MAC addresses are kept.

set -u
export LC_ALL=C
[ "$(uname -s)" = Linux ] || { echo "Run this on the Linux live USB, not on macOS."; exit 1; }
[ "$(id -u)" = 0 ] || { echo "Run with sudo: sudo bash $0 $*"; exit 1; }

# Results go to the Desktop of the user who ran sudo (the live session's "ubuntu" user).
U="${SUDO_USER:-root}"
UHOME="$(getent passwd "$U" | cut -d: -f6)"; UHOME="${UHOME:-/root}"
DEST="$(sudo -H -u "$U" xdg-user-dir DESKTOP 2>/dev/null)"
{ [ -n "$DEST" ] && [ "$DEST" != "$UHOME" ]; } || DEST="$UHOME/Desktop"
mkdir -p "$DEST"

# Read MSR $1 on CPU $2 (default 0). Prints 16 hex digits, or nothing if unreadable.
rd() { dd if="/dev/cpu/${2:-0}/msr" bs=8 count=1 skip=$(( $1 )) iflag=skip_bytes 2>/dev/null | od -An -tx8 | tr -d ' \n'; }
# Non-zero ACPI GPE counters.
gpes() { grep -H . /sys/firmware/acpi/interrupts/gpe[0-9A-F][0-9A-F] 2>/dev/null | grep -v ':  *0 '; }
# IA32_TSC_ADJUST (MSR 0x3B) per core: non-zero or unequal values mean CpuTscSync is needed.
tsc_adjust() { local c; for c in /dev/cpu/[0-9]*; do echo "cpu${c##*/} 0x3B=$(rd 0x3B "${c##*/}")"; done; }

# ---------------------------------------------------------------- optional sleep test
if [ "${1:-}" = --sleeptest ]; then
  T="${2:-run}"; RES="$DEST/nuc9-sleeptest-$T.txt"
  modes="$(cat /sys/power/mem_sleep 2>/dev/null)"
  modprobe msr 2>/dev/null
  echo "Sleep test '$T': the NUC suspends for 60 s and should wake by itself (RTC alarm)."
  grep -qw deep /sys/power/mem_sleep 2>/dev/null && echo deep > /sys/power/mem_sleep
  {
    echo "label: $T"; echo "mem_sleep offered: $modes"; echo "mem_sleep used: $(cat /sys/power/mem_sleep)"
    echo "== GPE counts before"; gpes
    echo "== TSC_ADJUST before"; tsc_adjust
    T0=$(date +%s); rtcwake -m mem -s 60; T1=$(date +%s)
    echo "rtcwake returned after $(( T1 - T0 )) s (about 60-70 = clean; much less = something else woke it)"
    sleep 5
    echo "pm_wakeup_irq: $(cat /sys/power/pm_wakeup_irq 2>/dev/null || echo none)"
    echo "== TSC_ADJUST after (values that changed or differ between cores after resume mean CpuTscSync)"; tsc_adjust
    echo "== GPE counts after (the counter that grew is the wake source)"; gpes
    echo "== wakeup sources"; cat /sys/kernel/debug/wakeup_sources 2>/dev/null
    echo "== kernel log tail"; dmesg | tail -n 300
  } > "$RES" 2>&1
  chown "$U": "$RES" 2>/dev/null
  echo "Done: $RES (copy it off before rebooting; the live session is wiped)"
  exit 0
fi
# ---------------------------------------------------------------- optional display test
if [ "${1:-}" = --displaytest ]; then
  T="${2:-run}"; RES="$DEST/nuc9-display-$T.txt"
  echo "Display test '$T': re-probing every connector (the screen may blink)."
  {
    echo "label: $T (the monitor should be on this output now)"
    dmesg -C; echo 0x6 > /sys/module/drm/parameters/debug 2>/dev/null
    for s in /sys/class/drm/card*-*/status; do [ -e "$s" ] && echo detect > "$s" 2>/dev/null; done
    sleep 3; echo 0 > /sys/module/drm/parameters/debug 2>/dev/null
    for c in /sys/class/drm/card*-*; do
      [ -e "$c/status" ] || continue
      echo "== ${c##*/} status=$(cat "$c/status") enabled=$(cat "$c/enabled" 2>/dev/null)"; cat "$c/modes" 2>/dev/null
      if [ -s "$c/edid" ]; then
        if command -v edid-decode >/dev/null; then edid-decode "$c/edid"; else od -An -tx1 "$c/edid"; fi
      fi
    done
    echo "== i915_display_info"; cat /sys/kernel/debug/dri/*/i915_display_info 2>/dev/null
    echo "== kernel log of the re-probe"; dmesg
  } > "$RES" 2>&1
  chown "$U": "$RES" 2>/dev/null
  echo "Done: $RES"
  grep '^== card' "$RES" | grep ' status=connected' | sed 's/^== /connected: /'
  exit 0
fi
[ -n "${1:-}" ] && { echo "Unknown option '$1'. Run with no options, --sleeptest <label> or --displaytest <label>."; exit 1; }

# ---------------------------------------------------------------- main run
NAME="nuc9-data-$(date +%Y%m%d-%H%M)"
OUT="/tmp/$NAME"                         # staged in /tmp, then packed to the Desktop
rm -rf "$OUT"; mkdir -p "$OUT/acpi" || exit 1
N=0; TOTAL=25
say()  { N=$((N + 1)); echo "[$N/$TOTAL] $*"; echo "$(date +%T) $*" >> "$OUT/steps.txt"; }
warn() { echo "!! $*" | tee -a "$OUT/WARNING.txt"; }
run()  { local f="$1"; shift; { echo "\$ $*"; timeout 60 "$@"; } > "$OUT/$f" 2>&1; }
trap 'pkill -x stress-ng 2>/dev/null; echo; echo "Stopped. Partial data is in $OUT"; exit 130' INT

decode_limits() {
  local u l p c t r
  u=$(rd 0x606); l=$(rd 0x610); p=$(rd 0x614); c=$(rd 0xCE); t=$(rd 0x1A2); r=$(rd 0x1AD)
  if [ -n "$u" ] && [ -n "$l" ]; then
    local U=$((0x$u)) L=$((0x$l)) P=$((0x${p:-0}))
    awk -v pu=$(( U & 15 )) -v tu=$(( (U >> 16) & 15 )) -v tdp=$(( P & 0x7FFF )) \
        -v a=$(( L & 0x7FFF )) -v e1=$(( (L >> 15) & 1 )) -v y=$(( (L >> 17) & 31 )) -v z=$(( (L >> 22) & 3 )) \
        -v b=$(( (L >> 32) & 0x7FFF )) -v e2=$(( (L >> 47) & 1 )) -v k=$(( (L >> 63) & 1 )) 'BEGIN {
      w = 1 / 2^pu; s = 1 / 2^tu
      printf "TDP (0x614)      = %.1f W\n", tdp * w
      printf "PL1 (0x610)      = %.1f W, enabled=%d\n", a * w, e1
      printf "Tau              = %.1f s\n", 2^y * (1 + z / 4) * s
      printf "PL2              = %.1f W, enabled=%d\n", b * w, e2
      printf "0x610 locked     = %d (1 = fixed by the BIOS until reboot)\n", k }'
  else
    echo "RAPL MSRs 0x606/0x610 unreadable"
  fi
  [ -n "$c" ] && echo "Base ratio (0xCE) = $(( (0x$c >> 8) & 0xFF )) x 100 MHz"
  [ -n "$t" ] && echo "TjMax (0x1A2)     = $(( (0x$t >> 16) & 0xFF )) C, TCC offset = $(( (0x$t >> 24) & 0x3F )) C"
  if [ -n "$r" ]; then
    local R=$((0x$r)) i
    printf 'Turbo ratios (0x1AD) for 1..8 active cores:'
    for i in 0 1 2 3 4 5 6 7; do printf ' %d' $(( (R >> (8 * i)) & 0xFF )); done
    echo ' (x 100 MHz)'
  fi
}

chr() { printf "\\$(printf '%03o' "$1")"; }

# OpenCore DeviceProperties path of a PCI device, e.g. PciRoot(0x0)/Pci(0x1c,0x0)/Pci(0x0,0x0)
devpath() {
  local p seg dev out="PciRoot(0x0)"
  p=$(readlink -f "$1")
  for seg in $(echo "${p#*/pci0000:00/}" | tr '/' ' '); do
    case "$seg" in
      [0-9a-f][0-9a-f][0-9a-f][0-9a-f]:*) dev=${seg##*:}; out="$out/Pci(0x$(printf '%x' $(( 16#${dev%.*} ))),0x${dev#*.})" ;;
    esac
  done
  echo "$out"
}

# Readable inventory of every device with its IDs (becomes HARDWARE.txt).
hw_summary() {
  local k d s n u i c drv ap st line fam mod stp b8 b9 b10 b11 m pid
  echo "NUC9 hardware inventory, $(date -u '+%Y-%m-%d %H:%M') UTC"

  echo; echo "== System and firmware"
  for k in sys_vendor product_name product_version board_vendor board_name board_version \
           bios_vendor bios_version bios_date bios_release ec_firmware_release; do
    [ -r "/sys/class/dmi/id/$k" ] && printf '%-22s %s\n' "$k" "$(cat "/sys/class/dmi/id/$k")"
  done
  printf '%-22s %s\n' "ME firmware" "$(cat /sys/class/mei/mei0/fw_ver 2>/dev/null | tr '\n' ' ')"
  printf '%-22s %s\n' "Thunderbolt NVM" "$(cat /sys/bus/thunderbolt/devices/0-0/nvm_version 2>/dev/null)"

  echo; echo "== CPU"
  fam=$(awk -F': ' '/^cpu family/ {print $2; exit}' /proc/cpuinfo)
  mod=$(awk -F': ' '/^model\t/ {print $2; exit}' /proc/cpuinfo)
  stp=$(awk -F': ' '/^stepping/ {print $2; exit}' /proc/cpuinfo)
  grep -m1 'model name' /proc/cpuinfo | sed 's/[[:space:]]*:/:/'
  if [ -n "$fam" ] && [ -n "$mod" ] && [ -n "$stp" ]; then
    printf 'family %s, model %s (0x%X), stepping %s, CPUID signature 0x%X\n' "$fam" "$mod" "$mod" "$stp" \
      $(( ((mod >> 4) << 16) | (fam << 8) | ((mod & 15) << 4) | stp ))
  fi
  grep -m1 microcode /proc/cpuinfo | sed 's/[[:space:]]*:/:/'
  lscpu | grep -vE '^(Flags|Vulnerability)'

  echo; echo "== Memory modules"
  dmidecode -t 17 2>/dev/null | grep -E '^[[:space:]]*(Locator|Size|Type|Speed|Configured Memory Speed|Manufacturer|Part Number|Rank):'

  echo; echo "== PCI devices: slot  vendor:device  subsystem  rev  class  driver  ACPI path  OpenCore path  name"
  for d in /sys/bus/pci/devices/*; do
    [ -e "$d/vendor" ] || continue
    s=${d##*/}; drv=$(readlink "$d/driver" 2>/dev/null)
    ap=$(cat "$d/firmware_node/path" 2>/dev/null)
    printf '%s  %s:%s  sub %s:%s  rev %s  class %s  %-16s %-28s %-46s %s\n' "$s" \
      "$(cut -c3- "$d/vendor")" "$(cut -c3- "$d/device")" "$(cut -c3- "$d/subsystem_vendor")" "$(cut -c3- "$d/subsystem_device")" \
      "$(cut -c3- "$d/revision")" "$(cut -c3- "$d/class")" "drv=${drv##*/}" "${ap:--}" "$(devpath "$d")" \
      "$(lspci -s "$s" 2>/dev/null | cut -d' ' -f2-)"
  done

  echo; echo "== USB devices: port  vendor:product  speed  class  name  [drivers]"
  for u in /sys/bus/usb/devices/*; do
    [ -r "$u/idVendor" ] || continue
    n=${u##*/}
    drv=$(for i in "$u/$n":*; do [ -e "$i/driver" ] && { k=$(readlink "$i/driver"); echo "${k##*/}"; }; done | sort -u | tr '\n' ' ')
    printf '%-9s %s:%s  %5s Mb/s  class %s  %s %s  [%s]\n' "$n" "$(cat "$u/idVendor")" "$(cat "$u/idProduct")" \
      "$(cat "$u/speed" 2>/dev/null)" "$(cat "$u/bDeviceClass" 2>/dev/null)" \
      "$(cat "$u/manufacturer" 2>/dev/null)" "$(cat "$u/product" 2>/dev/null)" "${drv% }"
  done

  echo; echo "== HDA audio codecs"
  for c in /proc/asound/card*/codec#*; do
    [ -e "$c" ] && { echo "$c"; grep -E '^(Codec|Vendor Id|Subsystem Id|Revision Id):' "$c"; }
  done

  echo; echo "== Display connectors: connector  status  EDID maker-product  monitor name  preferred mode"
  for c in /sys/class/drm/card*-*; do
    [ -e "$c/status" ] || continue
    st=$(cat "$c/status"); line="${c##*/}  $st"
    if [ "$st" = connected ] && [ -s "$c/edid" ]; then
      read -r b8 b9 b10 b11 < <(od -An -tu1 -j8 -N4 "$c/edid")
      m=$(( (${b8:-0} << 8) | ${b9:-0} )); pid=$(( (${b11:-0} << 8) | ${b10:-0} ))
      line="$line  $(chr $(( ((m >> 10) & 31) + 64 )))$(chr $(( ((m >> 5) & 31) + 64 )))$(chr $(( (m & 31) + 64 )))-$(printf '%04X' "$pid")"
      # Monitor name: the EDID descriptor tagged 0xFC (one of the four 18-byte blocks at 54/72/90/108).
      for o in 54 72 90 108; do
        read -r b8 b9 b10 b11 < <(od -An -tu1 -j$o -N4 "$c/edid")
        if [ "${b8:-1}${b9:-1}${b10:-1}" = 000 ] && [ "${b11:-0}" = 252 ]; then
          line="$line  \"$(dd if="$c/edid" bs=1 skip=$((o + 5)) count=13 2>/dev/null | tr -cd '[:print:]' | sed 's/ *$//')\""
        fi
      done
      line="$line  $(head -1 "$c/modes" 2>/dev/null)"
    fi
    echo "$line"
  done

  echo; echo "== Storage"
  lsblk -d -o NAME,MODEL,SIZE,TRAN,REV

  echo; echo "== Network interfaces"
  for i in /sys/class/net/*; do
    n=${i##*/}; [ "$n" = lo ] && continue
    drv=$(readlink "$i/device/driver" 2>/dev/null); d=$(readlink -f "$i/device" 2>/dev/null)
    echo "$n  driver=${drv##*/}  device=${d##*/}"
  done

  echo; echo "== Input devices"
  awk '/^I:/ {id = substr($0, 4)} /^N:/ {print id "  " substr($0, 4)}' /proc/bus/input/devices

  echo; echo "== I2C/SMBus devices"
  for d in /sys/bus/i2c/devices/*; do [ -r "$d/name" ] && echo "${d##*/}  $(cat "$d/name")"; done
}

# MSR 0x64F (CORE_PERF_LIMIT_REASONS, Skylake and later): what is capping the CPU clock.
LR_NAMES=([0]=PROCHOT [1]=THERMAL [4]=RESIDENCY [5]=AVG_THERMAL [6]=VR_THERM [7]=VR_CURRENT [8]=OTHER [10]=PL1 [11]=PL2 [12]=MAX_TURBO [13]=TURBO_ATTEN)
lr() { local v=$1 b s=""; for b in 0 1 4 5 6 7 8 10 11 12 13; do [ $(( (v >> b) & 1 )) = 1 ] && s="$s ${LR_NAMES[$b]}"; done; echo "${s:- none}"; }

throttle_log() {
  local i p l x tj=100
  x=$(rd 0x1A2); [ -n "$x" ] && tj=$(( (0x$x >> 16) & 0xFF ))
  echo "Limit reasons every 5 s during the 120 s all-core load (MSR 0x64F)."
  echo "active = limiting right now; seen = logged at any time since boot."
  echo "PL1/PL2 = BIOS power limits, THERMAL/PROCHOT = temperature, VR_CURRENT = board power-delivery current,"
  echo "MAX_TURBO = the CPU's normal multi-core turbo ceiling (not a problem)."
  echo
  for i in $(seq 0 5 115); do
    p=$(rd 0x198); l=$(rd 0x64F); x=$(rd 0x1B1)
    if [ -n "$l" ]; then
      printf '%4ss  %5s MHz  pkg %3s C  active:%-32s seen:%s\n' "$i" \
        "$([ -n "$p" ] && echo $(( ((0x$p >> 8) & 0xFF) * 100 )))" \
        "$([ -n "$x" ] && echo $(( tj - ((0x$x >> 16) & 0x7F) )))" \
        "$(lr $(( 0x$l & 0xFFFF )))" "$(lr $(( (0x$l >> 16) & 0xFFFF )))"
    else
      echo "${i}s  MSR 0x64F unreadable"
    fi
    sleep 5
  done
}

ECIO=/sys/kernel/debug/ec/ec0/io
ecdump() { timeout 10 cat "$ECIO" > "$OUT/ec-ram-$1.bin" 2>/dev/null; }
# EC bytes that change between idle and full load are fan-speed and temperature candidates.
ec_diff() {
  local f
  for f in idle-1 idle-2 load-1 load-2; do
    [ -s "$OUT/ec-ram-$f.bin" ] || { echo "EC RAM not readable (ec_sys module or ACPI EC missing)"; return; }
  done
  echo "EC RAM bytes that changed. Columns: offset, idle-1, idle-2, load-1, load-2 (decimal)."
  echo "'<- idle/load' marks bytes steady at idle and steady under load but different between them:"
  echo "the best fan-speed / temperature candidates (fan RPM is often two neighbouring bytes)."
  echo
  paste <(od -An -v -tu1 -w1 "$OUT/ec-ram-idle-1.bin") <(od -An -v -tu1 -w1 "$OUT/ec-ram-idle-2.bin") \
        <(od -An -v -tu1 -w1 "$OUT/ec-ram-load-1.bin") <(od -An -v -tu1 -w1 "$OUT/ec-ram-load-2.bin") |
    awk '{ if ($1 != $2 || $1 != $3 || $1 != $4) {
             m = ($1 == $2 && $3 == $4 && $1 != $3) ? "  <- idle/load" : ""
             printf "0x%02X  %3d %3d %3d %3d%s\n", NR - 1, $1, $2, $3, $4, m } }'
}

# EFI memory map, runtime regions and firmware info (for OpenCore Booter quirks / MmioWhitelist).
efi_map() {
  local d t k
  local names=(Reserved LoaderCode LoaderData BootServicesCode BootServicesData RuntimeServicesCode
               RuntimeServicesData Conventional Unusable ACPIReclaim ACPINVS MMIO MMIOPortSpace PalCode Persistent)
  echo "== EFI firmware"
  for k in fw_platform_size fw_vendor runtime config_table systab; do
    [ -r "/sys/firmware/efi/$k" ] && { echo "-- $k"; cat "/sys/firmware/efi/$k"; }
  done
  echo; echo "== EFI runtime regions (mapped for macOS at boot; MMIO entries are MmioWhitelist candidates)"
  printf '%-22s %-20s %-12s %s\n' type start size_KB attribute
  for d in /sys/firmware/efi/runtime-map/*; do
    [ -r "$d/type" ] || continue
    t=$(( $(cat "$d/type") ))
    printf '%-22s 0x%016X   %-12s %s\n' "${names[$t]:-type$t}" "$(( $(cat "$d/phys_addr") ))" \
      "$(( $(cat "$d/num_pages") * 4 ))" "$(cat "$d/attribute")"
  done | sort -b -k2,2
  echo; echo "== memory map handed to the kernel (/sys/firmware/memmap)"
  for d in /sys/firmware/memmap/*; do
    [ -r "$d/start" ] && printf '0x%016X-0x%016X  %s\n' "$(( $(cat "$d/start") ))" "$(( $(cat "$d/end") ))" "$(cat "$d/type")"
  done | sort
  echo; echo "== full EFI memory map (only when booted with efi=debug)"
  grep -E 'efi: mem[0-9]' "$OUT/dmesg.txt" || echo "not present: add efi=debug to the kernel line at boot to get it"
}

wifi_bt() {
  local n w c
  echo "== Wi-Fi"
  w=""; for n in /sys/class/net/*; do [ -d "$n/wireless" ] && { w=${n##*/}; break; }; done
  if [ -z "$w" ]; then
    echo "RESULT: no wireless interface. Linux does not see the AX200 either (BIOS WLAN setting, card or driver)."
  else
    n=$(readlink "/sys/class/net/$w/device/driver"); echo "interface $w, driver ${n##*/}"
    ethtool -i "$w" 2>/dev/null | grep -E 'firmware|bus-info'
    rfkill list
    if command -v nmcli >/dev/null; then
      timeout 20 nmcli radio wifi on; sleep 5
      timeout 45 nmcli -f SSID,BSSID,CHAN,FREQ,RATE,SIGNAL,SECURITY dev wifi list --rescan yes ifname "$w"
      c=$(timeout 20 nmcli -t -f BSSID dev wifi list --rescan no ifname "$w" 2>/dev/null | grep -c .)
    else
      timeout 45 iw dev "$w" scan > /tmp/nuc9-wifiscan.txt 2>&1
      cat /tmp/nuc9-wifiscan.txt; c=$(grep -c '^BSS ' /tmp/nuc9-wifiscan.txt)
    fi
    if [ "${c:-0}" -gt 0 ]; then echo "RESULT: Wi-Fi scan found $c networks: the AX200 hardware works."
    else echo "RESULT: Wi-Fi scan found nothing: check rfkill above, the antennas, or the BIOS WLAN setting."; fi
    echo; iw dev "$w" info 2>/dev/null; echo; iw list 2>/dev/null
  fi
  echo; echo "== Bluetooth"
  ls /sys/class/bluetooth/ 2>/dev/null || echo "no Bluetooth controller"
  timeout 10 btmgmt info 2>&1
  command -v hciconfig >/dev/null && timeout 10 hciconfig -a
  if command -v bluetoothctl >/dev/null; then
    timeout 10 bluetoothctl show
    timeout 10 bluetoothctl power on >/dev/null 2>&1
    timeout 25 bluetoothctl --timeout 15 scan on > /tmp/nuc9-btscan.txt 2>&1
    cat /tmp/nuc9-btscan.txt; c=$(grep -c 'NEW.*Device' /tmp/nuc9-btscan.txt)
    if [ "${c:-0}" -gt 0 ]; then echo "RESULT: Bluetooth scan saw $c devices in 15 s: the radio works."
    else echo "RESULT: Bluetooth scan saw no devices (none discoverable nearby, or a radio problem)."; fi
  fi
}

# Read-only fio tests per NVMe drive: 4K random read at queue depth 1 and 32, 1 MB sequential.
nvme_fio() {
  local b j
  for b in /dev/nvme[0-9]n1; do
    [ -e "$b" ] || continue
    for j in "4k-randread-QD1 randread 4k 1" "4k-randread-QD32 randread 4k 32" "1M-seqread-QD8 read 1M 8"; do
      set -- $j
      echo "======== $b  $1"
      timeout 60 fio --name="$1" --filename="$b" --readonly --direct=1 --ioengine=libaio \
        --rw="$2" --bs="$3" --iodepth="$4" --runtime=15 --time_based --group_reporting 2>&1
    done
  done
}

say "Preflight: is this a clean, direct boot?"
{ echo "sys_vendor: $(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)  product: $(cat /sys/class/dmi/id/product_name 2>/dev/null)"
  echo "lockdown: $(cat /sys/kernel/security/lockdown 2>/dev/null)"; echo "cmdline: $(cat /proc/cmdline)"
  echo "OpenCore variables present:"; ls /sys/firmware/efi/efivars 2>/dev/null | grep -i 4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102
} > "$OUT/preflight.txt" 2>&1
grep -qi apple /sys/class/dmi/id/sys_vendor 2>/dev/null && \
  warn "SMBIOS says Apple: Linux was booted THROUGH OpenCore. Reboot, press F10 and pick the USB stick directly."
ls /sys/firmware/efi/efivars 2>/dev/null | grep -qi 4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102 && \
  warn "Caution: OpenCore NVRAM variables exist. Harmless if they are leftovers from macOS boots; the SMBIOS and ACPI checks decide whether OpenCore ran this boot."
grep -q '\[none\]' /sys/kernel/security/lockdown 2>/dev/null || \
  warn "Kernel lockdown is active (Secure Boot on?): VBT, EC, xHCI and other debugfs data will be missing. Turn Secure Boot off in the BIOS for a full run."
grep -qw efi=debug /proc/cmdline || echo "   note: booted without efi=debug, so the full EFI memory map is skipped (optional)."

say "ACPI tables"
cp -r /sys/firmware/acpi/tables/. "$OUT/acpi/" 2>/dev/null
ls -lR "$OUT/acpi" > "$OUT/acpi-list.txt" 2>&1
[ -s "$OUT/acpi/DSDT" ] || warn "DSDT missing or empty: the ACPI copy failed."
if grep -lqa -e ZPSS -e ACDT "$OUT"/acpi/SSDT* 2>/dev/null; then
  warn "OpenCore SSDTs found: Linux was booted THROUGH OpenCore. Reboot, press F10 and pick the USB stick directly. (Continuing anyway.)"
fi

say "CPU registers, idle (CFG Lock, power limits, turbo ratios)"
systemctl stop thermald 2>/dev/null      # thermald can rewrite the RAPL limit in MSR 0x610
modprobe msr 2>/dev/null
for m in 0x17 0x35 0x3A 0x8B 0xCE 0xE2 0x194 0x198 0x19C 0x1A0 0x1A2 0x1A4 0x1AA 0x1AD 0x1B0 0x1B1 0x1FC \
         0x601 0x606 0x610 0x614 0x638 0x648 0x649 0x64A 0x64B 0x64C 0x64F 0x65C 0x690 \
         0x770 0x771 0x772 0x773 0x774 0x777; do
  v=$(rd $m); printf '%-6s = %s\n' "$m" "${v:+0x}${v:-unreadable}"
done > "$OUT/msr.txt"
for c in /dev/cpu/[0-9]*; do
  n=${c##*/}; e=$(rd 0xE2 "$n")
  if [ -n "$e" ]; then echo "cpu$n 0xE2=0x$e CFG Lock=$(( (0x$e >> 15) & 1 ))"; else echo "cpu$n 0xE2 unreadable"; fi
done > "$OUT/cfglock.txt"
decode_limits > "$OUT/cpu-limits.txt" 2>&1
tsc_adjust > "$OUT/tsc-adjust.txt" 2>&1

say "Kernel log (before anything re-probes hardware)"
dmesg > "$OUT/dmesg.txt" 2>&1

say "PCI, USB, CPU and ACPI wake table"
# Titan Ridge powers down with nothing attached and then has no PCI devices or USB ports to see.
# If it is missing, switch it on through the firmware's WMI force_power (temporary; resets at reboot).
if ! lspci -nn -d 8086: 2>/dev/null | grep -qiE '8086:15e[7-9a-c]'; then
  modprobe intel-wmi-thunderbolt 2>/dev/null
  FP=""; for f in /sys/bus/wmi/devices/*/force_power; do [ -e "$f" ] && { FP=$f; break; }; done
  if [ -n "$FP" ]; then
    echo 1 > "$FP" 2>/dev/null; sleep 8; echo 1 > /sys/bus/pci/rescan 2>/dev/null; sleep 2
    echo "Thunderbolt force-powered via $FP" > "$OUT/tb-force-power.txt"
  else
    warn "Thunderbolt controller not visible and no force_power control: plug any USB-C device into a Thunderbolt port and rerun for Thunderbolt data."
  fi
fi
lspci -nn -d 8086: 2>/dev/null | grep -iE '8086:15e[7-9a-c]' >> "$OUT/tb-force-power.txt"
run wakeup.txt     cat /proc/acpi/wakeup
run lspci.txt      lspci -nnvvk
run lspci-tree.txt lspci -tvnn
run lsusb.txt      sh -c 'lsusb; echo; lsusb -t'
run cpu.txt        lscpu
run power.txt      sh -c 'cat /sys/power/state /sys/power/mem_sleep'
run lspci-config-space.txt lspci -nn -xxxx         # full 4 KB config space of every device

say "Boot state and all EFI NVRAM variables (read-only)"
{ echo "== secure boot"; mokutil --sb-state
  echo "== kernel lockdown"; cat /sys/kernel/security/lockdown
  echo "== kernel"; uname -a; cat /proc/cmdline
  echo "== clocks (system time vs RTC; a reset RTC hints at a CMOS reset)"; date -u; hwclock -r --utc
  echo "== boot entries"; efibootmgr -v
  echo "== EFI variables of interest (names only)"
  ls /sys/firmware/efi/efivars | grep -iE 'opencore|^Setup-|CpuSetup|PchSetup|SaSetup'
} > "$OUT/boot-state.txt" 2>&1
mkdir -p "$OUT/efivars"                  # every variable: BIOS Setup, boot entries, OpenCore/Apple leftovers
for v in /sys/firmware/efi/efivars/*; do
  [ -f "$v" ] && cat "$v" > "$OUT/efivars/${v##*/}.bin" 2>/dev/null
done
ls -l /sys/firmware/efi/efivars > "$OUT/efivars-list.txt" 2>&1

say "EFI memory map and runtime MMIO regions (for OpenCore Booter quirks)"
efi_map > "$OUT/efi-memmap.txt" 2>&1

say "Power limits, P-states, C-states and thermal trips (sysfs)"
{ grep -rs . /sys/class/powercap/intel-rapl*/ | grep -v energy_uj     # includes intel-rapl-mmio, the second set of limits
  grep -s . /sys/devices/system/cpu/intel_pstate/* /sys/devices/system/cpu/cpu0/cpufreq/* \
            /sys/devices/system/cpu/cpu0/cpuidle/state*/name /sys/devices/system/cpu/cpu0/cpuidle/state*/desc \
            /sys/devices/system/cpu/cpu0/cpuidle/state*/latency
  grep -m1 microcode /proc/cpuinfo; grep -m1 -o -w hwp_epp /proc/cpuinfo
} > "$OUT/cpu-power-sysfs.txt" 2>&1
for z in /sys/class/thermal/thermal_zone*; do
  [ -e "$z/type" ] || continue
  echo "== ${z##*/} $(cat "$z/type") temp=$(cat "$z/temp" 2>/dev/null)"
  for t in "$z"/trip_point_*_temp; do [ -e "$t" ] && echo "${t##*/} $(cat "$t") $(cat "${t%_temp}_type")"; done
done > "$OUT/thermal.txt" 2>&1

say "Installing tools into the live session (needs Ethernet; 2-4 minutes)"
PKGS="acpica-tools nvme-cli smartmontools lm-sensors i2c-tools edid-decode stress-ng iw cpuid intel-gpu-tools vainfo ethtool lshw hwinfo inxi 7zip fio linux-tools-$(uname -r)"
if timeout 20 getent hosts archive.ubuntu.com >/dev/null 2>&1; then
  { timeout 120 add-apt-repository -y -n universe; timeout 300 apt-get update; } > "$OUT/apt.txt" 2>&1
  for p in $PKGS; do
    DEBIAN_FRONTEND=noninteractive timeout 300 apt-get install -y --no-install-recommends \
      -o DPkg::Lock::Timeout=120 "$p" < /dev/null >> "$OUT/apt.txt" 2>&1 || echo "$p" >> "$OUT/MISSING-PACKAGES.txt"
  done
  [ -s "$OUT/MISSING-PACKAGES.txt" ] && warn "Some tools did not install: $(tr '\n' ' ' < "$OUT/MISSING-PACKAGES.txt")"
else
  warn "No network: tools not installed, so several sections will be thin. Connect Ethernet and rerun for full data."
fi

say "CPUID"
command -v cpuid >/dev/null && timeout 60 cpuid -1 > "$OUT/cpuid.txt" 2>&1

say "Hardware inventory: every device with its IDs, driver and OpenCore path"
hw_summary > "$OUT/HARDWARE.txt" 2>&1
run lspci-ids.txt lspci -nnk -D
run lspci-vmm.txt lspci -vmmnn -D
run lsmod.txt     lsmod
cat /proc/bus/input/devices > "$OUT/input-devices.txt" 2>&1
find /sys/devices -name modalias 2>/dev/null | while read -r f; do
  echo "${f#/sys/devices/}  $(cat "$f" 2>/dev/null)"
done | sed 's|/modalias  |  |' > "$OUT/modaliases.txt"
if command -v lshw >/dev/null; then
  timeout 120 lshw -short -numeric > "$OUT/lshw-short.txt" 2>&1
  timeout 120 lshw -numeric > "$OUT/lshw.txt" 2>&1
fi
HWC="--bios --cpu --memory --pci --usb --gfxcard --monitor --sound --network --bluetooth --disk --storage-ctrl --usb-ctrl --keyboard --mouse"
if command -v hwinfo >/dev/null; then
  timeout 120 hwinfo --short $HWC > "$OUT/hwinfo-short.txt" 2>&1
  timeout 180 hwinfo $HWC > "$OUT/hwinfo.txt" 2>&1
fi
command -v inxi >/dev/null && timeout 120 inxi -Fxxxa -c0 > "$OUT/inxi.txt" 2>&1

say "CPU idle, single-core and all-core load test with throttle reasons and EC snapshots (about 3.5 minutes; fans will spin up)"
modprobe ec_sys 2>/dev/null               # read-only EC access (write_support stays off)
TS=""
for t in "/usr/lib/linux-tools/$(uname -r)/turbostat" /usr/lib/linux-tools/*/turbostat /usr/lib/linux-tools-*/turbostat; do
  [ -x "$t" ] && { TS="$t"; break; }
done
[ -n "$TS" ] || warn "turbostat missing: no frequency/power/temperature log."
sleep 20                                  # let the package installs settle before the idle sample
ecdump idle-1; sleep 5; ecdump idle-2
[ -n "$TS" ] && timeout 60 "$TS" --num_iterations 1 --interval 5 > "$OUT/turbostat-idle.txt" 2>&1
if command -v stress-ng >/dev/null; then
  stress-ng --cpu 1 --taskset 2 --cpu-method matrixprod --timeout 20 >/dev/null 2>&1 & SP=$!
  [ -n "$TS" ] && timeout 60 "$TS" --quiet --cpu 2 --interval 2 --num_iterations 9 > "$OUT/turbostat-1core.txt" 2>&1
  wait $SP; sleep 10
  stress-ng --cpu 0 --cpu-method matrixprod --timeout 120 >/dev/null 2>&1 & SP=$!
  throttle_log > "$OUT/throttle-reasons.txt" 2>&1 &
  ( sleep 60; for m in 0x198 0x19C 0x1B1 0x64F 0x690 0x6B0 0x6B1 0x610; do
      v=$(rd $m); echo "$m = ${v:+0x}${v:-unreadable}"; done ) > "$OUT/msr-under-load.txt" 2>&1 &
  ( sleep 100; ecdump load-1; sleep 10; ecdump load-2 ) &
  [ -n "$TS" ] && timeout 160 "$TS" --quiet --Summary --interval 2 --num_iterations 70 > "$OUT/turbostat-load.txt" 2>&1
  wait
  ec_diff > "$OUT/ec-ram-diff.txt" 2>&1
else
  warn "stress-ng missing: no load test."
fi

say "7-Zip benchmark (about 1.5 minutes; run '7zz b' on macOS later to compare)"
SZ=""; for z in 7zz 7z 7za; do command -v "$z" >/dev/null && { SZ=$z; break; }; done
if [ -z "$SZ" ] && timeout 20 getent hosts archive.ubuntu.com >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive timeout 300 apt-get install -y --no-install-recommends \
    -o DPkg::Lock::Timeout=120 p7zip-full < /dev/null >> "$OUT/apt.txt" 2>&1
  command -v 7z >/dev/null && SZ=7z
fi
if [ -n "$SZ" ]; then
  sleep 45                                # cool down so the boost budget is full again, like a fresh macOS run
  { echo "== $SZ b   (all threads)"; timeout 300 "$SZ" b
    echo; echo "== $SZ b -mmt1   (one thread)"; timeout 300 "$SZ" b -mmt1
  } > "$OUT/7zip-bench.txt" 2>&1
else
  warn "7-Zip not available: no benchmark."
fi

say "SMBIOS and memory SPD"
timeout 60 dmidecode > "$OUT/dmidecode-full.txt" 2>&1
modprobe i2c-dev 2>/dev/null; modprobe ee1004 2>/dev/null
command -v decode-dimms >/dev/null && timeout 60 decode-dimms > "$OUT/spd.txt" 2>&1
cp /sys/firmware/dmi/tables/DMI "$OUT/smbios-table.bin" 2>/dev/null
cp /sys/firmware/dmi/tables/smbios_entry_point "$OUT/smbios-entry-point.bin" 2>/dev/null

say "NVMe drives (read-only: details, 4 GB sequential read, fio random-read tests)"
{ lsblk -o NAME,MODEL,SIZE,TRAN,PHY-SEC,LOG-SEC,FSTYPE,PARTTYPENAME
  for n in /dev/nvme[0-9]; do
    [ -e "$n" ] || continue; echo "======== $n"
    timeout 30 nvme id-ctrl -H "$n"; timeout 30 nvme id-ns -H "${n}n1"
    timeout 30 nvme smart-log "$n"; timeout 30 nvme fw-log "$n"
    timeout 30 nvme get-feature "$n" -f 0x0c -H; timeout 30 nvme get-feature "$n" -f 0x02 -H
    timeout 60 smartctl -x "$n"
  done
} > "$OUT/nvme.txt" 2>&1
for b in /dev/nvme[0-9]n1; do
  [ -e "$b" ] && { echo "== $b"; timeout 90 dd if="$b" of=/dev/null bs=1M count=4096 iflag=direct 2>&1; }
done > "$OUT/nvme-seqread.txt"
if command -v fio >/dev/null; then nvme_fio > "$OUT/nvme-fio.txt" 2>&1; else warn "fio missing: no NVMe random-read test."; fi

say "ACPI-to-PCI map, GPE counters and sleep states"
{ for d in /sys/bus/pci/devices/*; do
    echo "${d##*/} class=$(cat "$d/class") id=$(cat "$d/vendor"):$(cat "$d/device") acpi=$(cat "$d/firmware_node/path" 2>/dev/null) wake=$(cat "$d/power/wakeup" 2>/dev/null) d3cold=$(cat "$d/d3cold_allowed" 2>/dev/null)"
  done; echo
  for d in /sys/bus/acpi/devices/*; do
    echo "$(cat "$d/path" 2>/dev/null) hid=$(cat "$d/hid" 2>/dev/null) sta=$(cat "$d/status" 2>/dev/null)"
  done
} > "$OUT/acpi-pci-map.txt" 2>&1
{ grep -H . /sys/firmware/acpi/interrupts/* | grep -v ':  *0 '; echo
  cat /sys/firmware/acpi/pm_profile /sys/power/mem_sleep
  cat /sys/kernel/debug/wakeup_sources 2>/dev/null
  grep -rs . /sys/kernel/debug/pmc_core/ 2>/dev/null | head -400
} > "$OUT/gpe-sleep.txt" 2>&1
cat /proc/interrupts > "$OUT/interrupts.txt"; cat /proc/ioports > "$OUT/ioports.txt"; cat /proc/iomem > "$OUT/iomem.txt"

say "USB ports: ACPI names, physical location, raw xHCI port registers, wake flags"
{ echo "port  connect_type  ACPI path  USB2/USB3 peer  device-in-port  location(_PLD)  physical_location"
  for p in /sys/bus/usb/devices/usb*/*:1.0/usb*-port*; do
    [ -e "$p" ] || continue
    pl=""; for f in "$p"/physical_location/*; do [ -r "$f" ] && pl="$pl ${f##*/}=$(cat "$f")"; done
    echo "${p##*/} connect=$(cat "$p/connect_type" 2>/dev/null) acpi=$(cat "$p/firmware_node/path" 2>/dev/null) peer=$(basename "$(readlink "$p/peer" 2>/dev/null)") dev=$(basename "$(readlink "$p/device" 2>/dev/null)") location=$(cat "$p/location" 2>/dev/null)${pl}"
  done; echo
  grep -H . /sys/bus/usb/devices/*/power/wakeup
} > "$OUT/usb-ports.txt" 2>&1
# Raw xHCI registers: macOS numbers ports by these indexes; the protocol capabilities say which are USB2/USB3.
for x in /sys/kernel/debug/usb/xhci/*; do
  [ -d "$x" ] || continue; echo "======== $x"
  grep -Hs . "$x"/reg-cap "$x"/reg-op "$x"/reg-ext-protocol* "$x"/reg-ext-legsup* "$x"/ports/port*/portsc
done > "$OUT/xhci-ports.txt" 2>&1
timeout 60 lsusb -v 2>/dev/null > "$OUT/lsusb-v.txt"
# DisplayLink (USB vendor 17e9): chip model, USB speed and the port it hangs off.
{ lsusb -d 17e9: || echo "no DisplayLink device found"
  lsusb -t | grep -iE -B2 'Class=(Vendor Specific|Video)'
  timeout 30 lsusb -v -d 17e9: 2>/dev/null
} > "$OUT/displaylink.txt" 2>&1
cat /sys/kernel/debug/usb/devices 2>/dev/null > "$OUT/usb-devices.txt"

say "Thunderbolt and USB-C (read-only)"
{ timeout 30 boltctl domains; timeout 30 boltctl list -a
  for d in /sys/bus/thunderbolt/devices/*; do
    [ -e "$d" ] || continue; echo "== $d"
    for k in security nvm_version boot_acl iommu_dma_protection deauthorization vendor device vendor_name device_name generation authorized rx_speed tx_speed rx_lanes tx_lanes; do
      [ -r "$d/$k" ] && echo "$k: $(cat "$d/$k" 2>/dev/null)"
    done
  done
  ls /sys/bus/wmi/devices/*/force_power 2>/dev/null; ls /sys/class/typec/
  dmesg | grep -iE 'thunderbolt|_OSC|pciehp|tps6598|ucsi|typec'
} > "$OUT/thunderbolt.txt" 2>&1
timeout 60 cat /sys/bus/thunderbolt/devices/0-0/nvm_active*/nvmem > "$OUT/tb-nvm-active.bin" 2>/dev/null

say "Firmware inventory (read-only, no updates)"
timeout 90 fwupdmgr get-devices --show-all --json < /dev/null > "$OUT/fwupd-devices.json" 2>&1
timeout 90 fwupdmgr security --json < /dev/null > "$OUT/fwupd-security.json" 2>&1
{ for k in fw_ver fw_status hbm_ver dev_state kind trc; do
    [ -r "/sys/class/mei/mei0/$k" ] && { echo "== $k"; cat "/sys/class/mei/mei0/$k"; }
  done
  echo "== HFSTS registers (PCI 00:16.0)"
  for r in 40 48 60 64 68 6c; do echo "0x$r = $(setpci -s 00:16.0 "$r.l" 2>&1)"; done
} > "$OUT/me-status.txt" 2>&1

say "Audio codec, pins and HDMI ELD"
run codecs.txt sh -c 'for f in /proc/asound/card*/codec#*; do echo "=== $f"; cat "$f"; done'
run pins.txt   sh -c 'for f in /sys/class/sound/hwC*D*/init_pin_configs; do echo "=== $f"; cat "$f"; done'
run aplay.txt  aplay -l
timeout 60 alsa-info --stdout < /dev/null > "$OUT/alsa-info.txt" 2>&1
{ cat /proc/asound/cards /proc/asound/pcm
  for c in /proc/asound/card[0-9]*; do amixer -c "${c##*card}" contents; done
  for f in /proc/asound/card*/eld#*; do echo "=== $f"; cat "$f"; done
  for f in /sys/class/sound/hwC*D*/driver_pin_configs; do echo "=== $f"; cat "$f"; done
} > "$OUT/alsa-mixer-eld.txt" 2>&1
grep -q 'Codec:' "$OUT/codecs.txt" 2>/dev/null || warn "No HDA codec listed (SOF audio driver?). Reboot the live USB with snd_intel_dspcfg.dsp_driver=1 added to the kernel line and rerun."

say "Network adapters, Wi-Fi scan and Bluetooth scan"
{ for i in /sys/class/net/e* /sys/class/net/w*; do
    [ -e "$i" ] || continue; n=${i##*/}; echo "== $n"
    ethtool -i "$n"; ethtool "$n" | grep -iE 'speed|duplex|link detected|wake'; ethtool --show-eee "$n"
  done
  rfkill list; command -v iw >/dev/null && iw reg get
} > "$OUT/network.txt" 2>&1
wifi_bt > "$OUT/wifi-bluetooth.txt" 2>&1
grep '^RESULT' "$OUT/wifi-bluetooth.txt" | sed 's/^/   /'

say "Sensors and EC RAM, after the tests (read-only)"
command -v sensors >/dev/null && timeout 30 sensors > "$OUT/sensors.txt" 2>&1
ecdump later-1; sleep 2; ecdump later-2

say "Display: EDID, VBT and connector re-probe (the screen may blink)"
for c in /sys/class/drm/card*-*; do
  [ -e "$c/status" ] || continue; n=${c##*/}
  echo "== $n status=$(cat "$c/status") enabled=$(cat "$c/enabled" 2>/dev/null)"; cat "$c/modes" 2>/dev/null
  cat "$c/edid" > "$OUT/edid-$n.bin" 2>/dev/null
  if [ -s "$OUT/edid-$n.bin" ]; then
    command -v edid-decode >/dev/null && edid-decode "$OUT/edid-$n.bin" > "$OUT/edid-$n.txt" 2>&1
  else
    rm -f "$OUT/edid-$n.bin"
  fi
done > "$OUT/drm-connectors.txt" 2>&1
D=""
for f in /sys/kernel/debug/dri/*/i915_display_info; do [ -e "$f" ] && { D=${f%/*}; break; }; done
if [ -n "$D" ]; then
  for f in i915_display_info i915_vbt i915_opregion i915_capabilities i915_dmc_info i915_frequency_info; do
    timeout 20 cat "$D/$f" > "$OUT/$f" 2>/dev/null
  done
else
  warn "i915 debugfs not found (kernel lockdown or Secure Boot on?): no VBT or display-engine data."
fi
command -v intel_vbt_decode >/dev/null && [ -s "$OUT/i915_vbt" ] && intel_vbt_decode --file "$OUT/i915_vbt" > "$OUT/vbt-decoded.txt" 2>&1
G=""; for f in /sys/class/drm/card*/gt_RP0_freq_mhz; do [ -e "$f" ] && { G=${f%/*}; break; }; done
if [ -n "$G" ]; then
  { for k in gt_RPn_freq_mhz gt_RP1_freq_mhz gt_RP0_freq_mhz gt_min_freq_mhz gt_max_freq_mhz gt_boost_freq_mhz gt_cur_freq_mhz gt_act_freq_mhz; do
      printf '%-20s %s\n' "$k" "$(cat "$G/$k" 2>/dev/null)"
    done
    echo "(RP0 = hardware maximum, 1250 expected on the i9-9980HK; RP1 = most efficient; RPn = minimum)"
    for k in rc6_enable rc6_residency_ms; do printf '%-20s %s\n' "$k" "$(cat "$G/power/$k" 2>/dev/null)"; done
  } > "$OUT/igpu-freq.txt" 2>&1
fi
setpci -s 00:00.0 50.w > "$OUT/ggc-dvmt.txt" 2>&1
dmesg | grep -iE 'lspcon|pcon|DMC|GuC|HuC|stolen|VBT' > "$OUT/i915-grep.txt"
dmesg -C                                  # full log already saved; the next capture is the re-probe alone
echo 0x6 > /sys/module/drm/parameters/debug 2>/dev/null
for s in /sys/class/drm/card*-*/status; do [ -e "$s" ] && echo detect > "$s" 2>/dev/null; done
sleep 3; echo 0 > /sys/module/drm/parameters/debug 2>/dev/null
dmesg > "$OUT/drm-debug-detect.txt"
command -v vainfo >/dev/null && timeout 30 vainfo --display drm --device /dev/dri/renderD128 > "$OUT/vainfo.txt" 2>&1

say "Decompiling ACPI tables (GPRW/_PRW wake methods, GPE handlers, DMAR)"
if command -v iasl >/dev/null && [ -s "$OUT/acpi/DSDT" ]; then
  DSL=/tmp/nuc9-dsl; rm -rf "$DSL"; mkdir -p "$DSL"; cp "$OUT/acpi/DSDT" "$DSL/DSDT.aml"
  for f in "$OUT"/acpi/SSDT*; do [ -f "$f" ] && cp "$f" "$DSL/${f##*/}.aml"; done
  for f in "$OUT"/acpi/dynamic/SSDT*; do [ -f "$f" ] && cp "$f" "$DSL/SSDTdyn_${f##*/}.aml"; done   # no clash with static SSDTn
  ( cd "$DSL" || exit
    timeout 180 iasl -da -dl DSDT.aml SSDT*.aml > iasl.log 2>&1
    [ -s DSDT.dsl ] || for f in *.aml; do timeout 60 iasl -d "$f" >> iasl.log 2>&1; done    # fallback: one at a time
    cp "$OUT/acpi/DMAR" DMAR.aml 2>/dev/null && timeout 60 iasl -d DMAR.aml >> iasl.log 2>&1 )
  mkdir -p "$OUT/acpi-dsl"; cp "$DSL"/*.dsl "$DSL/iasl.log" "$OUT/acpi-dsl/" 2>/dev/null
  { echo "== GPE handlers and GPRW/_PRW definitions"
    grep -nE 'Method \((GPRW|_PRW|_L[0-9A-F]{2}|_E[0-9A-F]{2})' "$OUT"/acpi-dsl/*.dsl
    echo; echo "== every GPRW call (GPE number, deepest sleep state)"
    grep -nE 'GPRW \(0x' "$OUT"/acpi-dsl/*.dsl
    echo; echo "== Name (_PRW) packages"
    grep -nE -A3 'Name \(_PRW' "$OUT"/acpi-dsl/*.dsl
  } > "$OUT/gpe-prw.txt" 2>&1
  grep -n 'Reserved Memory' "$OUT/acpi-dsl/DMAR.dsl" > "$OUT/dmar-rmrr.txt" 2>&1
else
  warn "iasl missing or no DSDT: tables not decompiled (the raw tables are in acpi/ and can be decompiled on the Mac)."
fi

say "Kernel journal and packing"
journalctl -k -b --no-pager > "$OUT/kernel-journal.txt" 2>&1
( cd "$OUT" && find . -type f -exec ls -l {} + > MANIFEST.txt )
TGZ="/tmp/$NAME.tar.gz"
tar czf "$TGZ" -C /tmp "$NAME" || { echo "!! tar failed. The data is still in $OUT: copy that folder off before rebooting."; exit 1; }

echo
HWF="$DEST/nuc9-hardware-${NAME#nuc9-data-}.txt"
cp "$OUT/HARDWARE.txt" "$HWF" 2>/dev/null && chown "$U": "$HWF" 2>/dev/null
if cp "$TGZ" "$DEST/" && cmp -s "$TGZ" "$DEST/$NAME.tar.gz"; then
  chown "$U": "$DEST/$NAME.tar.gz" 2>/dev/null
  echo "Done: $DEST/$NAME.tar.gz ($(du -h "$TGZ" | cut -f1))"
  [ -s "$HWF" ] && echo "Hardware list: $HWF"
  echo "The live session is wiped on reboot: copy these files off (USB stick, cloud) first."
else
  echo "!! Could not write to $DEST. The archive is $TGZ: copy it off before rebooting."
fi
if [ -s "$OUT/WARNING.txt" ]; then echo; echo "Warnings:"; cat "$OUT/WARNING.txt"; fi
