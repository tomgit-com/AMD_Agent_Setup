#!/bin/bash

# ==============================================================================
# Strix Halo (Ryzen AI Max / Radeon 8060S, gfx1151) Ollama Setup for CachyOS
# ==============================================================================
# Installs ROCm + Vulkan, configures the Ollama systemd service to actually use
# the integrated GPU, and sets the amdttm GTT kernel parameters so large models
# fit in unified memory.
#
# Default inference backend: Vulkan (currently the most reliable path on gfx1151)
# ROCm is installed alongside for tooling (rocminfo / rocm-smi) and optional use.
#
# Supports: CachyOS and other Arch-based distributions.
# ==============================================================================

set -euo pipefail

# ----------------------------------------------------------------------------
# Configuration
# ----------------------------------------------------------------------------
ROCM_PATH="/opt/rocm"
ROCM_ENV_FILE="/etc/profile.d/rocm.sh"
RENDER_GROUP="render"
VIDEO_GROUP="video"

# Ollama runs as a dedicated system user on Arch packages. The service must run
# with this user in the render/video groups, NOT your login user.
OLLAMA_SERVICE_USER="ollama"

# gfx1151 = Strix Halo. This is the correct ROCm override value for the 8060S.
# (Harmless under Vulkan, useful if you ever switch Ollama to the ROCm build.)
STRIX_GFX_VERSION="11.5.1"

# GTT (Graphics Translation Table) sizing in 4 KiB pages.
# Strix Halo uses GTT/UMA instead of a fixed VRAM carve-out, so this caps how
# much system RAM the iGPU may borrow for model weights + KV cache.
# Default below ~= 110 GiB. Tune to taste; leave headroom for the OS.
#   110 GiB = 110 * 1024 * 1024 / 4 = 28835840 pages
GTT_PAGES="28835840"

# TTM module name. On the CachyOS kernel (AMD patchset) the module is "amdttm",
# so the parameters are amdttm.pages_limit / amdttm.page_pool_size. Mainline
# kernels use plain "ttm". Auto-detected at runtime; this is just the fallback.
TTM_MODULE="amdttm"

# amdgpu.gttsize is an independent GTT cap in MiB and works regardless of the
# ttm module name. Set to roughly match GTT_PAGES (~108 GiB) as a belt-and-braces
# value. Set to empty string to skip.
GTTSIZE_MIB="110592"

# ROCm tooling packages (NOT the inference runtime — that's Ollama's job).
ROCM_PACKAGES=(
    rocm-hip-runtime
    rocm-smi-lib
    rocm-device-libs
    rocminfo
    rocm-opencl-runtime
)

# Vulkan packages needed for the vulkan inference backend + diagnostics.
VULKAN_PACKAGES=(
    vulkan-radeon
    vulkan-icd-loader
    vulkan-tools
)

# ----------------------------------------------------------------------------
# Helpers
# ----------------------------------------------------------------------------
log()  { echo -e "  $*"; }
ok()   { echo -e "  \xe2\x9c\x93 $*"; }
warn() { echo -e "  ! $*"; }
hdr()  { echo ""; echo "=== $* ==="; }

check_privileges() {
    if [ "$EUID" -ne 0 ]; then
        echo "This script requires root. Please run with sudo."
        exit 1
    fi
}

detect_distribution() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        echo "${ID:-unknown}"
    else
        echo "unknown"
    fi
}

is_arch_based() {
    case "$1" in
        cachyos|arch|manjaro|endeavouros|garuda) return 0 ;;
        *) return 1 ;;
    esac
}

# ----------------------------------------------------------------------------
# Hardware check — confirm we are actually on Strix Halo
# ----------------------------------------------------------------------------
check_strix_halo() {
    hdr "Verifying Strix Halo hardware"

    local gpu_line
    gpu_line=$(lspci -nn 2>/dev/null | grep -iE "VGA|Display|3D" | grep -i "AMD\|ATI" | head -1 || true)

    if [ -z "$gpu_line" ]; then
        warn "No AMD GPU found via lspci."
        read -p "  Continue anyway? (y/N): " c
        [ "$c" = "y" ] || [ "$c" = "Y" ] || { echo "Aborted."; exit 0; }
        return
    fi

    log "GPU: $gpu_line"

    # Strix Halo iGPU device id is 1002:1586. Warn (don't abort) if not matched,
    # since revisions/IDs can vary.
    if echo "$gpu_line" | grep -qi "1002:1586\|8060S\|STRIX"; then
        ok "Strix Halo / Radeon 8060S detected (gfx1151)."
    else
        warn "This does not look like Strix Halo. The script targets gfx1151."
        warn "It will still run, but the GTT/GFX defaults may not be optimal."
        read -p "  Continue anyway? (y/N): " c
        [ "$c" = "y" ] || [ "$c" = "Y" ] || { echo "Aborted."; exit 0; }
    fi
}

# ----------------------------------------------------------------------------
# Package installation
# ----------------------------------------------------------------------------
install_packages() {
    hdr "Installing ROCm + Vulkan packages"

    if ! command -v pacman &>/dev/null; then
        echo "Error: pacman not found — Arch-based distro required."
        exit 1
    fi

    log "Refreshing databases..."
    pacman -Sy --noconfirm

    local all=("${ROCM_PACKAGES[@]}" "${VULKAN_PACKAGES[@]}")
    log "Installing: ${all[*]}"
    for pkg in "${all[@]}"; do
        if pacman -S --noconfirm --needed "$pkg" 2>/dev/null; then
            ok "$pkg"
        else
            warn "$pkg not found in repos, skipping"
        fi
    done
}

# ----------------------------------------------------------------------------
# Install Ollama — prefer ollama-rocm AND ollama-vulkan both present.
# We install both builds where available; the service env selects Vulkan.
# ----------------------------------------------------------------------------
install_ollama() {
    hdr "Installing Ollama (both backends, Vulkan default)"

    if command -v ollama &>/dev/null; then
        ok "Ollama already installed: $(ollama --version 2>/dev/null || echo unknown)"
    fi

    # On Arch, ollama-rocm and ollama-vulkan conflict (both provide /usr/bin/ollama).
    # You cannot have both binaries at once. We install the Vulkan build as the
    # active runtime (our chosen default) and rely on ROCm *packages* (rocminfo,
    # rocm-smi) for tooling. If you prefer the rocm build, swap the order below.
    local candidates=(ollama-vulkan ollama-rocm ollama)
    local installed=false

    for pkg in "${candidates[@]}"; do
        if pacman -Si "$pkg" &>/dev/null; then
            if pacman -S --noconfirm --needed "$pkg"; then
                ok "Installed $pkg as the active Ollama runtime."
                installed=true
                break
            fi
        fi
    done

    if [ "$installed" = false ]; then
        # AUR fallback
        local aur=""
        command -v paru &>/dev/null && aur="paru"
        command -v yay  &>/dev/null && aur="yay"
        if [ -n "$aur" ] && [ -n "${SUDO_USER:-}" ]; then
            for pkg in ollama-vulkan ollama-rocm ollama; do
                if sudo -u "$SUDO_USER" $aur -Si "$pkg" &>/dev/null; then
                    sudo -u "$SUDO_USER" $aur -S --noconfirm --needed "$pkg"
                    ok "Installed $pkg via $aur (AUR)."
                    installed=true
                    break
                fi
            done
        fi
    fi

    if [ "$installed" = false ]; then
        warn "No packaged Ollama found; using official installer (no GPU build guarantees)."
        curl -fsSL https://ollama.com/install.sh | sh
    fi
}

# ----------------------------------------------------------------------------
# GPU group membership — for BOTH the login user and the ollama service user.
# The service user is what actually matters for the systemd daemon.
# ----------------------------------------------------------------------------
configure_groups() {
    hdr "Configuring render/video group membership"

    local users=()
    [ -n "${SUDO_USER:-}" ] && users+=("$SUDO_USER")
    id "$OLLAMA_SERVICE_USER" &>/dev/null && users+=("$OLLAMA_SERVICE_USER")

    if [ ${#users[@]} -eq 0 ]; then
        warn "No target users found."
        return
    fi

    for u in "${users[@]}"; do
        for g in "$RENDER_GROUP" "$VIDEO_GROUP"; do
            if getent group "$g" &>/dev/null; then
                if id -nG "$u" | grep -qw "$g"; then
                    log "$u already in $g"
                else
                    usermod -aG "$g" "$u"
                    ok "Added $u to $g"
                fi
            else
                warn "Group $g does not exist, skipping"
            fi
        done
    done
    log "Service-user group change takes effect on next service restart (done below)."
}

# ----------------------------------------------------------------------------
# Detect the correct TTM module name for the running kernel.
# CachyOS / AMD-patched kernels expose "amdttm"; mainline uses "ttm".
# We check which parameter the kernel actually accepts via /sys.
# ----------------------------------------------------------------------------
detect_ttm_module() {
    if [ -d /sys/module/amdttm ]; then
        echo "amdttm"
    elif [ -d /sys/module/ttm ]; then
        # Could still be the amd fork on some kernels; prefer config default
        # if the kernel string mentions cachyos.
        if uname -r | grep -qi cachyos && modinfo amdttm &>/dev/null; then
            echo "amdttm"
        else
            echo "ttm"
        fi
    else
        echo "$TTM_MODULE"
    fi
}

# ----------------------------------------------------------------------------
# Locate the active grub.cfg regardless of distro layout.
# ----------------------------------------------------------------------------
find_grub_cfg() {
    for p in /boot/grub/grub.cfg /boot/grub2/grub.cfg /efi/grub/grub.cfg; do
        [ -f "$p" ] && { echo "$p"; return; }
    done
    echo ""
}

# ----------------------------------------------------------------------------
# GTT kernel parameters — written to the bootloader.
# Hardened: backs up the config, detects ttm vs amdttm, refuses to blindly
# patch when multiple GRUB_CMDLINE lines exist, and verifies the edit took.
# ----------------------------------------------------------------------------
configure_gtt_kernel_params() {
    hdr "Configuring GTT kernel parameters"

    local ttm
    ttm=$(detect_ttm_module)
    log "TTM module for this kernel: ${ttm}"

    local params="${ttm}.pages_limit=${GTT_PAGES} ${ttm}.page_pool_size=${GTT_PAGES}"
    [ -n "$GTTSIZE_MIB" ] && params="${params} amdgpu.gttsize=${GTTSIZE_MIB}"
    log "Parameters to set: ${params}"

    # --- systemd-boot (CachyOS can use either) ------------------------------
    if [ -d /boot/loader/entries ] && command -v bootctl &>/dev/null && [ ! -f /etc/default/grub ]; then
        log "Detected systemd-boot."
        if [ -f /etc/kernel/cmdline ]; then
            cp -a /etc/kernel/cmdline "/etc/kernel/cmdline.bak.$(date +%s)"
            if grep -qE "${ttm}\.pages_limit" /etc/kernel/cmdline; then
                ok "${ttm} params already in /etc/kernel/cmdline"
            else
                sed -i "s|\$| ${params}|" /etc/kernel/cmdline
                ok "Appended params to /etc/kernel/cmdline"
            fi
            log "Run your kernel-install hook to regenerate entries (e.g. 'limine-mkinitcpio' / 'reinstall-kernels')."
        else
            local changed=false
            for entry in /boot/loader/entries/*.conf; do
                [ -f "$entry" ] || continue
                grep -qE "${ttm}\.pages_limit" "$entry" && continue
                if grep -q "^options " "$entry"; then
                    cp -a "$entry" "${entry}.bak.$(date +%s)"
                    sed -i "/^options /s|\$| ${params}|" "$entry"
                    ok "Patched $(basename "$entry")"
                    changed=true
                fi
            done
            [ "$changed" = false ] && warn "No loader entries patched."
        fi
        return
    fi

    # --- GRUB ----------------------------------------------------------------
    if [ ! -f /etc/default/grub ]; then
        warn "Neither systemd-boot nor GRUB detected. Add manually to your kernel cmdline:"
        echo "      ${params}"
        return
    fi

    log "Detected GRUB."

    # Always back up before touching anything.
    local backup="/etc/default/grub.bak.$(date +%s)"
    cp -a /etc/default/grub "$backup"
    ok "Backup written: $backup"

    # CRITICAL SAFETY CHECK: multiple GRUB_CMDLINE_LINUX_DEFAULT lines.
    # GRUB uses the LAST definition, so a stray earlier line is dead config and
    # a naive append to the first line silently does nothing. Refuse and report.
    local n_lines
    n_lines=$(grep -cE '^[[:space:]]*GRUB_CMDLINE_LINUX_DEFAULT=' /etc/default/grub || true)

    if [ "$n_lines" -gt 1 ]; then
        warn "Found ${n_lines} GRUB_CMDLINE_LINUX_DEFAULT lines in /etc/default/grub:"
        grep -nE '^[[:space:]]*GRUB_CMDLINE_LINUX_DEFAULT=' /etc/default/grub | sed 's/^/        /'
        echo ""
        warn "GRUB only honors the LAST one — the others are dead config."
        warn "Auto-editing is unsafe here. Please consolidate them into a SINGLE line,"
        warn "then re-run this script (or add the params to that line manually):"
        echo "        ${params}"
        echo ""
        warn "Skipping GRUB edit to avoid making things worse."
        return
    fi

    if [ "$n_lines" -eq 0 ]; then
        warn "No GRUB_CMDLINE_LINUX_DEFAULT line found. Adding one."
        echo "GRUB_CMDLINE_LINUX_DEFAULT=\"${params}\"" >> /etc/default/grub
    elif grep -qE "${ttm}\.pages_limit" /etc/default/grub; then
        ok "${ttm} params already present; leaving as-is."
    else
        # Single line, handles both "..." and '...' quoting.
        # Capture the line, strip surrounding quotes, append, rewrite with double quotes.
        local cur
        cur=$(grep -E '^[[:space:]]*GRUB_CMDLINE_LINUX_DEFAULT=' /etc/default/grub | head -1)
        local val="${cur#*=}"
        # Strip one layer of surrounding single or double quotes.
        val="${val%\"}"; val="${val#\"}"
        val="${val%\'}"; val="${val#\'}"
        # Also strip any pre-existing bare ttm/amdgpu.gttsize to avoid duplicates.
        val=$(echo "$val" | sed -E "s/[[:space:]]*(amd)?ttm\.(pages_limit|page_pool_size)=[0-9]+//g; s/[[:space:]]*amdgpu\.gttsize=[0-9]+//g" | xargs)
        local newval="${val} ${params}"
        # Replace the line in place.
        sed -i "s|^[[:space:]]*GRUB_CMDLINE_LINUX_DEFAULT=.*|GRUB_CMDLINE_LINUX_DEFAULT=\"${newval}\"|" /etc/default/grub
        ok "Updated GRUB_CMDLINE_LINUX_DEFAULT"
    fi

    # Verify the edit is actually present before regenerating.
    if ! grep -qE "${ttm}\.pages_limit" /etc/default/grub; then
        warn "Verification failed: params not found after edit. Restoring backup."
        cp -a "$backup" /etc/default/grub
        warn "Restored. Please edit /etc/default/grub manually and add:"
        echo "        ${params}"
        return
    fi
    ok "Verified params present in /etc/default/grub"

    # Regenerate grub.cfg at the detected path.
    local cfg
    cfg=$(find_grub_cfg)
    if [ -z "$cfg" ]; then
        warn "Could not find grub.cfg. Run grub-mkconfig manually for your layout."
        return
    fi
    if grub-mkconfig -o "$cfg"; then
        ok "Regenerated $cfg"
    else
        warn "grub-mkconfig failed. Your backup is at $backup"
    fi
}

# ----------------------------------------------------------------------------
# Interactive-shell ROCm env (login shells only — does NOT affect the service)
# ----------------------------------------------------------------------------
configure_rocm_env() {
    hdr "Writing ROCm environment for interactive shells"

    cat > "$ROCM_ENV_FILE" <<EOF
# ROCm environment for interactive shells — Strix Halo (gfx1151)
# Generated by setup_strix_halo_ollama.sh
# NOTE: This affects your terminal only, NOT the ollama systemd service.

export ROCM_PATH="${ROCM_PATH}"
export HIP_PATH="${ROCM_PATH}"
case ":\${PATH}:" in
    *":${ROCM_PATH}/bin:"*) ;;
    *) export PATH="\${PATH}:${ROCM_PATH}/bin" ;;
esac
export LD_LIBRARY_PATH="\${LD_LIBRARY_PATH:+\${LD_LIBRARY_PATH}:}${ROCM_PATH}/lib"
export HSA_OVERRIDE_GFX_VERSION="${STRIX_GFX_VERSION}"
EOF

    chmod 644 "$ROCM_ENV_FILE"
    ok "Wrote $ROCM_ENV_FILE (HSA_OVERRIDE_GFX_VERSION=${STRIX_GFX_VERSION})"
}

# ----------------------------------------------------------------------------
# THE IMPORTANT PART: Ollama systemd service override.
# This is what actually makes the iGPU work. A single drop-in, no stray files.
# ----------------------------------------------------------------------------
configure_ollama_service() {
    hdr "Configuring Ollama systemd service (Vulkan + iGPU enabled)"

    local dir="/etc/systemd/system/ollama.service.d"
    local override="${dir}/strix-halo.conf"

    mkdir -p "$dir"

    # Remove any conflicting drop-ins from older tooling so nothing overrides us.
    for stale in "${dir}/rocm.conf" "${dir}/override.conf"; do
        if [ -f "$stale" ]; then
            mv "$stale" "${stale}.disabled-by-strix-setup"
            warn "Disabled stale drop-in: $(basename "$stale")"
        fi
    done

    cat > "$override" <<EOF
# Strix Halo (gfx1151) Ollama configuration
# Generated by setup_strix_halo_ollama.sh
[Service]
# Clear any inline env inherited from other drop-ins, then set ours cleanly.
Environment=
# --- Backend selection: Vulkan ---
Environment="OLLAMA_VULKAN=1"
Environment="OLLAMA_LLM_LIBRARY=vulkan"
# --- The critical flag: allow the integrated GPU to be used at all ---
Environment="OLLAMA_IGPU_ENABLE=1"
# --- Force GPU offload of all layers ---
Environment="OLLAMA_NUM_GPU=999"
# --- Vulkan device selection (single iGPU = index 0) ---
Environment="GGML_VK_VISIBLE_DEVICES=0"
# Allow a single allocation larger than the default Vulkan max — needed so big
# models fit in one GTT block on unified memory.
Environment="GGML_VK_FORCE_MAX_ALLOC=1"
# --- Model storage / home for the service user ---
Environment="HOME=/var/lib/ollama"
Environment="OLLAMA_MODELS=/var/lib/ollama"
# --- ROCm paths (harmless under Vulkan; ready if you switch to ollama-rocm) ---
Environment="ROCM_PATH=${ROCM_PATH}"
Environment="HIP_PATH=${ROCM_PATH}"
Environment="HSA_OVERRIDE_GFX_VERSION=${STRIX_GFX_VERSION}"
# Ensure the service user can reach the render node.
SupplementaryGroups=${RENDER_GROUP} ${VIDEO_GROUP}
EOF

    chmod 644 "$override"
    ok "Wrote $override"

    systemctl daemon-reload
    ok "daemon-reload done"

    systemctl enable ollama &>/dev/null && ok "Service enabled" || true
    systemctl restart ollama
    ok "Service restarted"
}

# ----------------------------------------------------------------------------
# Optional shell setup (kept per request)
# ----------------------------------------------------------------------------
configure_user_bash_profile() {
    local u="${SUDO_USER:-}"
    [ -z "$u" ] && { warn "No SUDO_USER; skipping bash profile."; return; }
    id "$u" &>/dev/null || return

    hdr "Configuring bash profile for $u"
    local home prof
    home=$(eval echo "~$u")
    prof="${home}/.bash_profile"

    [ -f "$prof" ] || { touch "$prof"; chown "$u:$u" "$prof"; }

    if grep -q "# ROCm initialization" "$prof" 2>/dev/null; then
        log "Already present in $prof"
    else
        cat >> "$prof" <<'EOF'

# ROCm initialization - Added by setup_strix_halo_ollama.sh
if [ -f /etc/profile.d/rocm.sh ]; then
    source /etc/profile.d/rocm.sh
fi
EOF
        chown "$u:$u" "$prof"
        ok "Appended ROCm init to $prof"
    fi
}

change_shell_to_bash() {
    local u="${SUDO_USER:-}"
    [ -z "$u" ] && return
    id "$u" &>/dev/null || return

    hdr "Setting default shell to bash for $u"
    local cur
    cur=$(getent passwd "$u" | cut -d: -f7)
    case "$cur" in
        */bash) ok "Already bash"; return ;;
    esac
    [ -x /bin/bash ] || { warn "/bin/bash missing"; return; }
    chsh -s /bin/bash "$u"
    ok "Shell changed ($cur -> /bin/bash); effective on next login"
}

# ----------------------------------------------------------------------------
# Verification
# ----------------------------------------------------------------------------
verify() {
    hdr "Verification"

    log "Effective service environment:"
    systemctl show ollama --property=Environment | sed 's/^/    /'

    echo ""
    log "Looking for GPU pickup in the service log..."
    if journalctl -u ollama -b 2>/dev/null | grep -iE "igpu|library=Vulkan|inference compute" | tail -5 | sed 's/^/    /'; then
        :
    fi

    echo ""
    if command -v rocminfo &>/dev/null; then
        local g
        g=$(rocminfo 2>/dev/null | grep -oP 'gfx\d+' | head -1 || true)
        [ -n "$g" ] && ok "rocminfo reports: $g" || warn "rocminfo found no agent (reboot may be needed)"
    fi
}

print_summary() {
    echo ""
    echo "============================================================"
    echo "  Strix Halo + Ollama setup complete"
    echo "============================================================"
    echo ""
    echo "  Backend:            Vulkan (default), ROCm tooling installed"
    echo "  iGPU enabled:       OLLAMA_IGPU_ENABLE=1"
    echo "  GTT kernel params:  amdttm pages_limit/page_pool_size = ${GTT_PAGES} (~110 GiB)"
    echo "  Service drop-in:    /etc/systemd/system/ollama.service.d/strix-halo.conf"
    echo ""
    echo "  >>> REBOOT REQUIRED <<<"
    echo "  The amdttm kernel parameters and render-group membership only take"
    echo "  full effect after a reboot."
    echo ""
    echo "  After reboot, verify with:"
    echo "    systemctl show ollama --property=Environment   # OLLAMA_IGPU_ENABLE=1 present?"
    echo "    journalctl -u ollama -b | grep -iE 'igpu|Vulkan|inference'"
    echo "    ollama run qwen3:8b  &  ollama ps               # should show 100% GPU"
    echo "    nvtop                                           # watch GPU memory fill"
    echo ""
    echo "  If the GPU is still dropped after reboot, check the render node:"
    echo "    ls -l /dev/dri/renderD128 ; groups ${OLLAMA_SERVICE_USER}"
    echo ""
}

main() {
    echo ""
    echo "=== Strix Halo (gfx1151) Ollama Setup for CachyOS ==="

    check_privileges

    local distro
    distro=$(detect_distribution)
    log "Distribution: $distro"
    if ! is_arch_based "$distro"; then
        warn "Designed for Arch-based distros; detected '$distro'."
        read -p "  Continue anyway? (y/N): " c
        [ "$c" = "y" ] || [ "$c" = "Y" ] || { echo "Aborted."; exit 0; }
    fi

    check_strix_halo
    install_packages
    install_ollama
    configure_groups
    configure_gtt_kernel_params
    configure_rocm_env
    configure_ollama_service
    configure_user_bash_profile
    change_shell_to_bash
    verify
    print_summary
}

main "$@"
