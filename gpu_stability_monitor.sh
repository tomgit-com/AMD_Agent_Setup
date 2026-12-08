#!/bin/bash
# gpu_stability_monitor.sh — lightweight hardware sampler for Strix Halo (gfx1151).
#
# WHY: a gfx-ring hang on this APU can become a HARD FREEZE that logs nothing (no
# panic, no thermal event, no GPU-reset trace) — so a crash leaves no evidence of
# its cause. This samples temp / power / clocks / GPU-busy / memory to a logfile
# every few seconds and flushes each line, so the LAST line before a freeze shows
# the machine's state at the moment it died. Pair it with amdgpu.gpu_recovery=1
# (see setup_gpu_stability.sh): recovery turns most freezes into a logged MODE2
# reset + devcoredump, and this sampler captures therm/power around it.
#
# Usage:
#   ./gpu_stability_monitor.sh [interval_seconds] [logfile]
#     interval_seconds  default 5
#     logfile           default ~/gpu_stability_<host>_<ts>.log
# Run it in the background for the length of a run:
#   nohup ./gpu_stability_monitor.sh 5 > /dev/null 2>&1 &
# Read-only; no root needed. Stop with: pkill -f gpu_stability_monitor

set -u
INTERVAL="${1:-5}"
HOST="$(hostname)"
LOG="${2:-$HOME/gpu_stability_${HOST}_$(date +%Y%m%d-%H%M%S).log}"

# Find the amdgpu card sysfs dir (hwmon + device nodes).
CARD=""
for c in /sys/class/drm/card*/device; do
  [ -e "$c/vendor" ] || continue
  # 0x1002 = AMD
  [ "$(cat "$c/vendor" 2>/dev/null)" = "0x1002" ] && { CARD="$c"; break; }
done
HWMON=""
[ -n "$CARD" ] && HWMON="$(ls -d "$CARD"/hwmon/hwmon* 2>/dev/null | head -1)"

read_num(){ cat "$1" 2>/dev/null || echo ""; }   # raw sysfs read, empty on miss

echo "# gpu_stability_monitor  host=$HOST  interval=${INTERVAL}s  card=${CARD:-none}" >> "$LOG"
echo "# ts  edge_C  junction_C  tctl_C  gpu_busy%  sclk_MHz  ppt_W  vram_used_MiB  gtt_used_MiB  mem_used%  loadavg" >> "$LOG"

while true; do
  TS="$(date +%Y-%m-%dT%H:%M:%S)"
  edge=""; junction=""; tctl=""; ppt=""
  if [ -n "$HWMON" ]; then
    # temp*_label tells which sensor is which; values are milli-°C, power is micro-W
    for t in "$HWMON"/temp*_input; do
      [ -e "$t" ] || continue
      lbl="$(cat "${t%_input}_label" 2>/dev/null)"
      v="$(read_num "$t")"; [ -n "$v" ] && v=$(( v / 1000 ))
      case "$lbl" in
        edge) edge="$v";; junction) junction="$v";; "mem"|"tctl"|"Tctl") tctl="$v";;
      esac
    done
    p="$(read_num "$HWMON/power1_average")"; [ -z "$p" ] && p="$(read_num "$HWMON/power1_input")"
    [ -n "$p" ] && ppt=$(( p / 1000000 ))
  fi
  busy="$(read_num "$CARD/gpu_busy_percent")"
  sclk=""
  if [ -e "$CARD/pp_dpm_sclk" ]; then
    sclk="$(grep '\*' "$CARD/pp_dpm_sclk" 2>/dev/null | grep -oE '[0-9]+Mhz' | head -1 | tr -dc '0-9')"
  fi
  vram=""; gtt=""
  v="$(read_num "$CARD/mem_info_vram_used")"; [ -n "$v" ] && vram=$(( v / 1048576 ))
  g="$(read_num "$CARD/mem_info_gtt_used")";  [ -n "$g" ] && gtt=$(( g / 1048576 ))
  # from /proc/meminfo (locale-independent; `free` labels are localized)
  mempct="$(awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{if(t)printf "%.0f",(t-a)/t*100}' /proc/meminfo 2>/dev/null)"
  load="$(cut -d' ' -f1 /proc/loadavg)"
  printf '%s  %s  %s  %s  %s  %s  %s  %s  %s  %s  %s\n' \
    "$TS" "${edge:-NA}" "${junction:-NA}" "${tctl:-NA}" "${busy:-NA}" "${sclk:-NA}" \
    "${ppt:-NA}" "${vram:-NA}" "${gtt:-NA}" "${mempct:-NA}" "${load:-NA}" >> "$LOG"
  sync -d "$LOG" 2>/dev/null || true   # force the line to disk so it survives a freeze
  sleep "$INTERVAL"
done
