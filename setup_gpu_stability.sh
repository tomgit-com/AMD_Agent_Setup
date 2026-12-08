#!/bin/bash
# setup_gpu_stability.sh — make gfx1151 (Strix Halo) survive a GPU ring-timeout
# instead of hard-freezing the whole machine.
#
# ROOT CAUSE (observed + documented): under sustained GPU load the gfx1151 GPU
# ring can time out. If the kernel cannot recover it, the box HARD FREEZES with
# nothing logged (no panic / thermal / GPU-reset trace) and needs a power cycle.
# Forcing amdgpu.gpu_recovery=1 makes the driver do a MODE2 GPU reset and resume:
# the workload's GPU context dies (one episode/process errors out) but the MACHINE
# STAYS UP, and the kernel writes a ring-timeout trace + a devcoredump so the hang
# is finally diagnosable.
#
#   - Confirmed on gfx1151 (Framework community thread 82310): with gpu_recovery=1
#     "the MODE2 reset completed successfully and recovered the GPU. Without this,
#     today's event would have been a hard freeze."
#   - NOT the late-2025 linux-firmware MES bug: that hit the ROCm path; Vulkan was
#     unaffected, and that is fixed from firmware 20260110 onward. Check anyway:
#       pacman -Q linux-firmware        # want >= 1:20260110
#
# This edits GRUB_CMDLINE_LINUX_DEFAULT in /etc/default/grub and regenerates grub.
# Default flags applied: amdgpu.gpu_recovery=1  (primary fix).
# Optional experimental flags (see EXPERIMENTAL below) are OFF by default.
# Reboot afterwards, then verify:  cat /proc/cmdline | grep gpu_recovery

set -euo pipefail

# Primary, safe mitigation.
STABILITY_PARAMS=( "amdgpu.gpu_recovery=1" )

# EXPERIMENTAL (opt in with: EXPERIMENTAL=1 ./setup_gpu_stability.sh)
# amdgpu.dcdebugmask=0x10 : disable some DC power features implicated in hangs.
# amdgpu.mes=0            : disable MES scheduler — the MES reset path is what
#                          FAILS before MODE2 in the gfx1151 timeout logs; test
#                          only after gpu_recovery alone, may affect performance.
if [ "${EXPERIMENTAL:-0}" = "1" ]; then
  STABILITY_PARAMS+=( "amdgpu.dcdebugmask=0x10" "amdgpu.mes=0" )
fi

GRUB_FILE="/etc/default/grub"

if [ "$EUID" -ne 0 ]; then
  echo "This script edits $GRUB_FILE and regenerates GRUB — run with sudo."
  exit 1
fi
[ -f "$GRUB_FILE" ] || { echo "No $GRUB_FILE (not a GRUB system?). Add the params to your bootloader manually: ${STABILITY_PARAMS[*]}"; exit 1; }

# awk upsert: replace param if present, else append — to EXACTLY ONE line.
# Prefer GRUB_CMDLINE_LINUX_DEFAULT, fall back to GRUB_CMDLINE_LINUX only if the
# _DEFAULT line is absent. (Matching both — as a naive /^GRUB_CMDLINE_LINUX(_DEFAULT)?/
# does — writes the param twice and it shows up duplicated in /proc/cmdline.)
update_grub_cmdline_param() {
  local grub_file=$1 param_name=$2 param_value=$3 temp_file target_key
  if grep -qE '^GRUB_CMDLINE_LINUX_DEFAULT="' "$grub_file"; then
    target_key="GRUB_CMDLINE_LINUX_DEFAULT"
  elif grep -qE '^GRUB_CMDLINE_LINUX="' "$grub_file"; then
    target_key="GRUB_CMDLINE_LINUX"
  else
    return 1
  fi
  temp_file=$(mktemp)
  if ! awk -v key="$target_key" -v param_name="$param_name" -v param_value="$param_value" '
    BEGIN { updated = 0; pat = "^" key "=\"" }
    (updated == 0) && ($0 ~ pat) {
      line = $0
      sub(" " param_name "=[^\"]*", "", line)
      sub(/"$/, " " param_name "=" param_value "\"", line)
      print line; updated = 1; next
    }
    { print }
    END { if (updated == 0) exit 1 }
  ' "$grub_file" > "$temp_file"; then
    rm -f "$temp_file"; return 1
  fi
  mv "$temp_file" "$grub_file"
}

echo "--- gfx1151 GPU stability flags ---"
cp -a "$GRUB_FILE" "${GRUB_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
echo "Backed up $GRUB_FILE"
for kv in "${STABILITY_PARAMS[@]}"; do
  name="${kv%%=*}"; val="${kv#*=}"
  echo "  setting $name=$val"
  update_grub_cmdline_param "$GRUB_FILE" "$name" "$val" || { echo "Failed to set $name"; exit 1; }
done

echo "Regenerating GRUB config..."
if command -v grub-mkconfig &>/dev/null; then
  grub-mkconfig -o /boot/grub/grub.cfg
elif command -v update-grub &>/dev/null; then
  update-grub
elif command -v grub2-mkconfig &>/dev/null; then
  grub2-mkconfig -o /boot/grub2/grub.cfg
else
  echo "GRUB tools not found — regenerate manually."; exit 1
fi

echo ""
echo "Applied: ${STABILITY_PARAMS[*]}"
echo "REBOOT, then verify:  cat /proc/cmdline | grep -o 'amdgpu[^ ]*'"
echo "After a future hang you'll now get a trace + /sys/class/drm/card*/device/devcoredump/data"
