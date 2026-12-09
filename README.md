# Agent Setup

Collection of utilities for system optimization and AI model management on AMD hardware.

## 📋 Tools

### 1. AMD APU Shared-Memory Tuner

Configures the AMDGPU GTT/domain size for AMD APUs with shared memory by setting the `amdgpu.gttsize` kernel parameter.

**Main Script:** [`setup_vram_grub.sh`](setup_vram_grub.sh)

- Detects system RAM automatically from `/proc/meminfo`
- Calculates recommended GPU memory ceiling (leaves 16GB for system/CPU)
- Warns if allocation exceeds 90% of total RAM
- Automatically updates GRUB configuration with `amdgpu.gttsize`
- Supports multiple distributions (Debian, Ubuntu, Fedora, Arch, CachyOS, CentOS/RHEL)

**Usage:**

```
sudo ./setup_vram_grub.sh [target_ram_gb]
```

**Prerequisites:**

- Linux operating system (APU-based)
- Root access (required for GRUB modification)
- AMD APU with shared GPU/CPU memory (Ryzen AI, Ryzen with Radeon Graphics)

**Notes:**

- Always backup your GRUB config before making changes
- After modifying GRUB, the script automatically runs `update-grub` or `grub2-mkconfig`
- This tool is for APUs with shared memory only, not discrete GPUs
- Physical UMA VRAM reservation is controlled by BIOS/UEFI; this script only adjusts the kernel's GTT setting
- Allocating >90% of RAM to GPU may cause system instability or OOM kills
- Reboot required for changes to take effect

> **Note for Strix Halo (Ryzen AI Max / Radeon 8060S):** `amdgpu.gttsize` alone may not be
> enough to load large models. On these APUs you typically also want the `amdttm.pages_limit`
> and `amdttm.page_pool_size` parameters. The all-in-one [`setup_strix_halo_ollama.sh`](setup_strix_halo_ollama.sh)
> script (Tool 5) sets all three together and is the recommended path for that hardware.

---

### 2. Ollama Model Manager

Interactive shell script for managing Ollama models with a menu-driven interface.

**Script:** [`manage_ollama_model.sh`](manage_ollama_model.sh)

**Features:**

- List all installed Ollama models
- Pull new models from Ollama library
- Modify existing models with custom context window and temperature
- Create new models from base models with custom parameters

**Usage:**

```
./manage_ollama_model.sh
```

**Menu Options:**

1. **List all models** - Shows all locally available Ollama models
2. **Pull a model** - Download a model from the Ollama library
3. **Modify existing model** - Change context window and temperature, creating a new model
4. **Create new model** - Create a completely new model from a base model
5. **Exit** - Close the application

**Context Window:**

- Default: 4096 tokens
- Common values: 2048, 4096, 8192, 16384, 32768
- Higher values allow longer context but require more VRAM

**Temperature:**

- Low (0.1-0.5): More focused and deterministic
- Medium (0.6-0.9): Balanced creativity and coherence
- High (1.0-2.0): More creative and random
- Default: 0.7

**Prerequisites:**

- Ollama installed and running
- At least one base model already pulled

**How It Works:** Script generates a temporary Modelfile with custom parameters and runs `ollama create`:

```
from <base-model>
parameter num_ctx <size>
parameter temperature <value>
```

---

### 3. AMD System Tools

Comprehensive AMD Linux system management with interactive menu-driven interface for performance optimization and monitoring.

**Script:** [`amd_system_tools.sh`](amd_system_tools.sh)

**Features:**

- GPU monitoring & control (rocm-smi wrapper)
- CPU frequency scaling configuration
- Memory performance tuning (NUMA, huge pages, swappiness)
- Thermal management (fan control, temperature monitoring)
- AMDGPU driver settings

**Usage:**

```
./amd_system_tools.sh
```

**Menu Options:**

1. **GPU Monitoring** - VRAM usage, clocks, power, temperature, utilization
2. **CPU Frequency Scaling** - Governor management (performance/balanced/power-save)
3. **Memory Performance Tuning** - NUMA, transparent huge pages, swappiness
4. **Thermal Management** - Fan control, thermal monitoring
5. **AMDGPU Driver Settings** - Power profiles, clocks, performance levels
6. **Exit** - Close the application

**Prerequisites:**

- ROCm drivers installed (for GPU features via rocm-smi)
- Root access (for system modifications)

**Detailed Features:**

**1. GPU Monitoring:**

- VRAM memory usage breakdown (total, used, free)
- GPU and memory clock speeds
- Power draw in watts
- Temperature readings (hotspot, membrane)
- GPU utilization percentage
- Requires ROCm drivers with `rocm-smi` installed

**2. CPU Frequency Scaling:**

- View current governor and clock frequencies
- Change scaling governor:
  * **Performance**: Maximum frequency, lowest latency (best for AI workloads)
  * **Balanced (schedutil)**: Dynamic scaling, good compromise
  * **Powersave**: Minimum frequency, longest battery life
- Automatically applies to all CPU cores

**3. Memory Performance Tuning:**

- View NUMA balancing status
- Transparent huge pages (THP) management:
  * **Always**: Reduces TLB misses, better for large workloads
  * **Never**: Lower latency, better for small/random access
  * **Defer/Explicit**: Conditional huge page allocation
- Swap behavior via swappiness (0-100):
  * Lower values (10-20): Prefer RAM, reduce disk I/O
  * Higher values (60-80): More aggressive swapping

**4. Thermal Management:**

- Real-time temperature monitoring (GPU hotspot/membrane)
- Fan speed control:
  * **Manual mode**: Set fixed fan speed (e.g., 100% for max cooling)
  * **Automatic mode**: Let ROCm manage fan curve
- Power profiling with thermal data

**5. AMDGPU Driver Settings:**

- Power profile modes:
  * **Compute**: High performance for compute workloads
  * **Balanced**: Mixed usage optimizations
  * **Power saving**: Reduced power consumption
- Clock monitoring (GPU, memory, SOC)
- Performance level control

**Use Cases:**

- **AI/ML training**: Set performance governor, disabled THP, max GPU clocks
- **Gaming**: Balanced governor, automatic fan control
- **Workstation**: Performance GPU, balanced CPU, manual fan if needed
- **Battery life**: Powersave governor, aggressive THP

---

### 4. ROCm + Ollama Initializer (CachyOS) — *legacy, RDNA 2 / RDNA 3*

One-shot setup script that installs and configures ROCm and Ollama for running LLMs on an AMD GPU under CachyOS (and other Arch-based distributions).

> ⚠️ **Not recommended for Strix Halo (Radeon 8060S / gfx1151).** This script targets
> discrete RDNA 2 / RDNA 3 cards. Its GFX auto-detection does not recognize gfx1151 and may
> fall back to a `1030` override, and it does not set `OLLAMA_IGPU_ENABLE=1`, which the
> integrated GPU on Strix Halo requires. If you are on a Ryzen AI Max APU, use
> [`setup_strix_halo_ollama.sh`](setup_strix_halo_ollama.sh) (Tool 5) instead.

**Script:** [`setup_rocm_ollama_cachyos.sh`](setup_rocm_ollama_cachyos.sh)

**Features:**

- Detects AMD GPU and warns if none is found
- Installs ROCm packages via `pacman` (`rocm-opencl-runtime`, `rocm-hip-runtime`, `rocm-smi-lib`, `rocm-device-libs`, `hip-runtime-amd`, `rocminfo`)
- Adds the current user to the `render` and `video` groups required for GPU access
- Writes a `/etc/profile.d/rocm.sh` environment file (`ROCM_PATH`, `HIP_PATH`, `LD_LIBRARY_PATH`)
- Auto-detects GPU GFX version (e.g. `gfx1030`, `gfx1100`) and sets `HSA_OVERRIDE_GFX_VERSION` for unsupported cards, with a manual fallback prompt
- Installs Ollama (via `pacman`, AUR helper `yay`/`paru`, or the official installer as a fallback)
- Creates a systemd drop-in (`/etc/systemd/system/ollama.service.d/rocm.conf`) so the service inherits ROCm environment variables
- Enables and starts (or restarts) the `ollama` systemd service
- Runs a post-install verification with `rocminfo` and `rocm-smi`

**Usage:**

```
sudo ./setup_rocm_ollama_cachyos.sh
```

**Prerequisites:**

- CachyOS or another Arch-based distribution
- AMD GPU (ROCm-supported or with a known GFX override)
- Root / sudo access
- Internet connection (for package downloads)

**Post-setup steps:**

1. Log out and back in (or reboot) so group membership changes (`render`/`video`) take effect.
2. Source the ROCm environment in the current shell:

```
source /etc/profile.d/rocm.sh
```

3. Pull and run an LLM:

```
ollama pull llama3
ollama run llama3
```

4. Verify GPU utilization:

```
rocm-smi --showutilization
```

**GFX Version Reference:**

| GPU Series              | HSA\_OVERRIDE\_GFX\_VERSION |
| ----------------------- | --------------------------- |
| RX 6000 (RDNA 2)        | `1030`                      |
| RX 7900 (RDNA 3)        | `1100`                      |
| RX 7800 / 7700 (RDNA 3) | `1101`                      |

**How It Works:** The script installs all required ROCm userspace libraries, configures the runtime environment persistently via `/etc/profile.d/rocm.sh`, and injects those same variables into the Ollama systemd service unit via a drop-in override file so that GPU acceleration is available both interactively and as a background service.

---

### 5. Strix Halo Ollama Setup (CachyOS) — *recommended for Ryzen AI Max / Radeon 8060S*

One-shot setup script tailored to **Strix Halo** APUs (Ryzen AI Max / Max+, Radeon 8060S, `gfx1151`). It fixes the issues that cause Ollama to load models on the CPU instead of the integrated GPU, and makes the configuration survive reboots.

**Script:** [`setup_strix_halo_ollama.sh`](setup_strix_halo_ollama.sh)

**Why a dedicated script:** On Strix Halo the integrated GPU is only used if Ollama is told to allow it (`OLLAMA_IGPU_ENABLE=1`), and large models only fit if the GTT (unified-memory) allocation is raised. The generic ROCm script (Tool 4) does neither and mis-detects the GFX version. This script handles both, with the correct `gfx1151` override.

**What it does:**

- Verifies the hardware looks like Strix Halo (Radeon 8060S / device `1002:1586`) and warns otherwise
- Installs both the ROCm tooling (`rocminfo`, `rocm-smi`) and the Vulkan stack (`vulkan-radeon`, `vulkan-tools`)
- Installs Ollama with **Vulkan as the default backend** (the most reliable path on `gfx1151` today); ROCm packages are installed alongside for diagnostics
- Writes a single, clean systemd drop-in (`/etc/systemd/system/ollama.service.d/strix-halo.conf`) that sets the flags that actually matter:
  * `OLLAMA_IGPU_ENABLE=1` — the critical flag that lets the iGPU be used at all
  * `OLLAMA_VULKAN=1` / `OLLAMA_LLM_LIBRARY=vulkan` — selects the Vulkan backend
  * `OLLAMA_NUM_GPU=999`, `GGML_VK_VISIBLE_DEVICES=0`, `GGML_VK_FORCE_MAX_ALLOC=1`
  * `OLLAMA_KEEP_ALIVE=5m` — finite idle timeout so GTT is reclaimed between models (not `-1`)
  * `HSA_OVERRIDE_GFX_VERSION=11.5.1` — correct value for `gfx1151`
  * `HOME` / `OLLAMA_MODELS` for the service user, plus `SupplementaryGroups=render video`
- **Automatically disables stale drop-ins** from older tooling (e.g. a leftover `rocm.conf` / `override.conf`) so they can't override the new configuration
- Sets the **GTT kernel parameters** (`amdttm.pages_limit`, `amdttm.page_pool_size`) plus `amdgpu.gttsize`, auto-detecting whether your kernel uses the `amdttm` or `ttm` module name. The ceiling is **derived from detected RAM** (leaving headroom for the OS) and kept strictly below physical RAM — see the unified-memory hazard note below
- **Auto-detects the bootloader** (systemd-boot vs. GRUB) and edits the right place; backs up the config first and verifies the edit took before regenerating
- Adds both your login user and the `ollama` service user to the `render` / `video` groups
- Optionally configures your login shell (bash profile sources the ROCm env)

**Usage:**

```
sudo ./setup_strix_halo_ollama.sh
```

**Prerequisites:**

- CachyOS or another Arch-based distribution
- AMD Ryzen AI Max / Max+ APU with Radeon 8060S (`gfx1151`)
- Root / sudo access
- Internet connection (for package downloads)

**Tunable defaults (top of the script):**

| Variable          | Default      | Meaning                                              |
| ----------------- | ------------ | ---------------------------------------------------- |
| `GTT_HEADROOM_GIB`  | `16`       | RAM (GiB) reserved for OS + containers; the rest is the ceiling |
| `GTT_GIB`           | *(auto)*   | GTT ceiling in GiB; set to skip auto-sizing (else RAM − headroom) |
| `GTTSIZE_MIB`       | *(auto)*   | `amdgpu.gttsize` in MiB (derived from `GTT_GIB`; set `""` to skip) |
| `OLLAMA_KEEP_ALIVE` | `5m`       | How long a model stays resident after its last request         |
| `VK_FORCE_MAX_ALLOC`| `1`        | Allow oversized single Vulkan allocations (`0` to disable)      |
| `STRIX_GFX_VERSION` | `11.5.1`   | ROCm GFX override for gfx1151                                   |
| `TTM_MODULE`        | `amdttm`   | Fallback TTM module name (auto-detected at runtime)            |

The GTT ceiling is **derived from detected RAM** (RAM − `GTT_HEADROOM_GIB`), matching the
convention in `setup_vram_grub.sh` / `Memory_Optimizer.py`. To force a specific size, e.g.
`GTT_GIB=64 sudo -E ./setup_strix_halo_ollama.sh`.

> **⚠️ Unified-memory hazard (read this).** On Strix Halo the iGPU and CPU share one memory
> pool, so the GTT ceiling **must stay strictly below physical RAM**. If the GPU may pin more
> than exists, amdgpu/TTM allocates unreclaimable memory the OOM killer cannot free, and the
> machine **hard-locks with no panic and no log** — this script previously shipped a hardcoded
> ~110 GiB ceiling that did exactly that on a 94 GiB box during unattended runs. The ceiling is
> now RAM-derived and the script refuses to apply one at or above physical RAM.
>
> Relatedly, `OLLAMA_KEEP_ALIVE=-1` (resident forever) is **not** used: a pinned model holds GTT
> that the next (or a second, mixed) model must allocate on top of. A finite idle timeout lets
> GTT be reclaimed between models.
>
> The ceiling only helps if a hung GPU can recover. If `nowatchdog` is on your kernel cmdline the
> hardware watchdog is disabled and a lockup stays frozen until a manual power cycle — the script
> now warns when it detects this. For unattended workloads, remove `nowatchdog`.

**⚠️ GRUB note (multiple `GRUB_CMDLINE_LINUX_DEFAULT` lines):**
If `/etc/default/grub` contains more than one `GRUB_CMDLINE_LINUX_DEFAULT` line, GRUB only
honors the **last** one — the others are dead config. The script detects this, refuses to
edit blindly, and asks you to consolidate them into a single line first. This avoids silently
appending parameters to a line that never gets loaded.

**Reboot required.** The GTT kernel parameters and group membership only take full effect after a reboot.

**Post-setup verification:**

```
# Confirm the iGPU flag reached the service
systemctl show ollama --property=Environment      # expect OLLAMA_IGPU_ENABLE=1

# Confirm the kernel picked up the GTT parameters
cat /proc/cmdline                                  # expect amdttm.* and amdgpu.gttsize

# Confirm a model loads on the GPU
ollama run qwen3:8b
ollama ps                                          # expect 100% GPU

# Watch GPU memory fill in real time
nvtop
```

**If the GPU is still dropped after reboot**, check the render-node permissions of the service user:

```
ls -l /dev/dri/renderD128
groups ollama
```

The `ollama` user must be in the `render` (and ideally `video`) group.

---

### 6. GPU Stability — gfx1151 sampler (+ gpu_recovery flag)

> **Update 2026-12-09 — the gfx-ring-timeout theory below did NOT hold; treat it as a lead,
> not a fix.** On a box that kept hard-freezing in multi-hour runs, forcing
> `amdgpu.gpu_recovery=1` did **not** prevent the freeze, and it produced **no devcoredump and
> no ring-timeout trace**. The sampler (further down) showed the **GPU healthy at the instant of
> the freeze** — full load, normal temps/power — and idling only *afterward*, because the hung
> machine stopped feeding it. So at least one class of these freezes is **not** a GPU-load ring
> timeout. `gpu_recovery=1` is harmless (leave it on — it genuinely helps a *real* ring timeout),
> but if it doesn't fix your freeze, the cause is elsewhere: set up a hardware watchdog so the
> box auto-reboots, and `kernel.panic_on_oops=1` + a `ramoops`/pstore region so the next hang
> leaves a trace. The **sampler below is the useful part** — it's what proved the GPU innocent.

On Strix Halo (gfx1151) a GPU **gfx-ring timeout under sustained load** *can* take the
*whole machine* down as a **hard freeze** — no kernel panic, no thermal event, no
GPU-reset trace, nothing in the journal (it just stops), requiring a power cycle. This was our
first hypothesis for freezes observed across multi-hour local-inference runs (but see the
update above — it did not explain ours).

**`setup_gpu_stability.sh`** sets `amdgpu.gpu_recovery=1` in the GRUB cmdline:

```bash
sudo ./setup_gpu_stability.sh      # then REBOOT
cat /proc/cmdline | grep -o 'amdgpu[^ ]*'   # verify gpu_recovery=1 is present
```

With recovery forced on, a ring timeout becomes a **MODE2 GPU reset the system
survives**: only the GPU workload (one process) dies, the machine stays up, and the
kernel writes a ring-timeout trace **and a devcoredump** (`/sys/class/drm/card*/device/devcoredump/data`)
so the hang is finally diagnosable. `EXPERIMENTAL=1 sudo ./setup_gpu_stability.sh`
additionally tries `amdgpu.dcdebugmask=0x10` + `amdgpu.mes=0` (only after testing the
default alone — may affect performance).

**Stay on Vulkan, not ROCm, for stability.** The ring hang is below the inference API,
so the backend won't prevent it — but on gfx1151 ROCm is the historically crash-prone
path (page faults, silent CPU fallback, GPU hangs) while Vulkan is stable. The late-2025
**linux-firmware MES bug** hit *ROCm only* (Vulkan was unaffected) and is fixed from
firmware `20260110` onward — check with `pacman -Q linux-firmware` (want ≥ `1:20260110`).

**Sampler — `gpu_stability_monitor.sh`** (run alongside a long job to capture state):

```bash
nohup ./gpu_stability_monitor.sh 5 > /dev/null 2>&1 &   # samples every 5s, flushes to disk
# logs ~/gpu_stability_<host>_<ts>.log: temp, GPU busy%, sclk, power, VRAM/GTT, mem%, load
pkill -f gpu_stability_monitor                           # stop
```

Each line is `sync`'d to disk, so the **last line before a freeze** shows temp/power/clocks
at the moment of death — the evidence a hard freeze otherwise destroys.

Refs: Framework community thread 82310 (gfx1151 ring timeout → `gpu_recovery=1` recovers via
MODE2); hardware-corner.net Strix-Halo ROCm firmware fix (the separate, ROCm-only firmware bug).

---

## Supported Hardware

- **GPU Memory Allocator:** AMD APUs with shared memory (Ryzen AI Max+ Pro 395, Ryzen 7/5 with Radeon Graphics, etc.)
- **Ollama Model Manager:** Any system running Ollama (Linux, macOS, Windows with WSL2)
- **AMD System Tools:** AMD CPU + AMD GPU systems with ROCm installed
- **ROCm + Ollama Initializer (Tool 4):** CachyOS / Arch-based distributions with a discrete AMD GPU (RDNA 2 / RDNA 3)
- **Strix Halo Ollama Setup (Tool 5):** CachyOS / Arch-based distributions on Ryzen AI Max / Max+ APUs (Radeon 8060S, `gfx1151`)

### GFX Version Quick Reference

| GPU Series                          | GFX        | HSA\_OVERRIDE\_GFX\_VERSION |
| ----------------------------------- | ---------- | --------------------------- |
| RX 6000 (RDNA 2)                    | gfx1030    | `1030`                      |
| RX 7900 (RDNA 3)                    | gfx1100    | `1100`                      |
| RX 7800 / 7700 (RDNA 3)             | gfx1101    | `1101`                      |
| Ryzen AI Max / Radeon 8060S (Strix Halo) | gfx1151 | `11.5.1`                    |