# Fedora desktop burn-in

A small, reusable hardware-acceptance kit adapted from the EPYCROCmShrine
burn-in. Intended for a conventional, RPM-based Fedora Workstation on
an AMD Ryzen desktop with optional NVIDIA or AMD graphics.

This is a test kit, not a benchmark suite or a hardware certification.
It does not install GPU drivers, alter BIOS settings, disable swap,
format disks, run destructive storage tests or automatically shut down
on high temperatures.

## 1. Before installing Fedora

- Confirm cooler mounting, fan headers, RAM seating, GPU seating, and
  CPU/GPU power connectors. Start with stock CPU settings and no
  undervolt; establish a JEDEC memory baseline before enabling XMP/EXPO.
- Run two complete MemTest86 or Memtest86+ passes on the **assembled**
  machine, even if the DIMMs passed in another computer. The new
  motherboard, slots, memory controller and settings are also under test.
- Install and update Fedora, reboot into the updated kernel, then install Git.

```bash
sudo dnf upgrade --refresh
sudo reboot
# After reboot:
sudo dnf install -y git
git clone <your-repository-url>
cd fedora-burnin
./install.sh
```

The install script enables rasdaemon (best effort) for persistent hardware
error reporting. It does not force ECC support where none exists.

## 2. Recommended sequence

Run in the completed case with the panels fitted and normal airflow.

```bash
# nvidia
sudo dnf install akmod-nvidia
sudo dnf install xorg-x11-drv-nvidia-cuda

sudo ./burnin.sh baseline
# Supervised: verify sensor readings and cooler behavior first.
sudo ./burnin.sh quick
# One hour, all logical CPUs:
sudo ./burnin.sh cpu
# Overnight memory test:
sudo systemd-inhibit --what=sleep:idle --mode=block --why="Memory burn-in" \
    ./burnin.sh ram --ram-seconds 43200
```

For remote testing use tmux before running these commands, so an SSH
disconnect does not terminate the job. Example: `tmux new -s burnin`.
Ctrl+B then D detaches; `tmux attach -t burnin` reconnects. The inhibitor
releases when the command finishes; no permanent suspend policy changes.

| Mode | Tests |
| --- | --- |
| baseline | Hardware and telemetry inventory only |
| quick | Five minutes CPU, then five minutes RAM |
| cpu | Extended verified CPU test, default one hour |
| ram | Extended checked RAM test, default twelve hours |
| all | Five-minute CPU, extended CPU, five-minute RAM, extended RAM |

`all` is provided for convenience once cooling behavior is known; do not
start an unattended all-mode test on an unvalidated build.

## 3. Adjusting the test

No file edits are necessary. By default the script uses `nproc`
(logical CPUs, including SMT). Six-core/twelve-thread example:

```bash
sudo ./burnin.sh cpu --workers 12 --cpu-seconds 1800
sudo ./burnin.sh ram --workers 12 --ram-seconds 21600
sudo ./burnin.sh ram --workers 12 --ram-mib 24576 --ram-seconds 43200
```

RAM allocation is recalculated at the start of each RAM test using
Linux's MemAvailable, minus the larger of 4096 MiB (configurable via
--reserve-mib) or 10% of usable system memory. Explicit --ram-mib is
rejected if it exceeds this budget. Close browsers and other large
applications first. The estimate is not a guarantee against memory
pressure: other processes may allocate more memory later. The script
does not disable Fedora's zram or swap. Review swap-out activity.

Durations are seconds: 300 = 5 min; 3600 = 1 h; 21600 = 6 h;
43200 = 12 h. Yes, twelve hours, Captain.

## 4. Live monitoring

In another tmux pane:

```bash
watch -n 2 sensors
sudo journalctl -kf
```

If available, the script samples NVIDIA temperatures and link information
with nvidia-smi as well, but it does **not** put the GPU under load.

Confirm that temperatures are actually being reported and settle
comfortably below the limits for the exact Ryzen and GPU models.
Stop if the fans fail, temperatures rise uncontrollably, throttling
persists, hardware errors appear, or the system becomes unstable.
Do not interpret absent sensor readings as good temperatures. There is
no automated thermal cutoff in this kit. Supervise the initial runs;
do not leave a questionable system unattended.

## 5. RTX 2070 Super and desktop-specific acceptance

The salvaged GPU needs its own test; a CPU/RAM result says nothing
about graphics stability. With the intended Fedora graphics driver
installed and working:

- Verify the displayed GPU model, PCIe link width and speed (host
  lspci), monitor temperatures and fans under sustained load.
  Link speed may drop at idle, so check under load.
- If nvidia-smi is available, use
  `watch -n 2 nvidia-smi`. Otherwise use the graphics driver's
  supported monitoring tools.
- Run a real 3D workload or game for 30–60 minutes at stock clocks.
  Look for artifacts, hangs, driver resets, excessive fan noise and
  thermal throttling. Use a dedicated VRAM checker if available.
- After independently establishing CPU and GPU cooling, test a
  combined realistic CPU/GPU workload in the case under supervision.
- Verify display outputs, audio, Ethernet/Wi-Fi, USB, suspend/resume,
  and several cold boots. Review SMART health for every intended disk.
  A SMART snapshot isn't a surface scan or a guarantee of drive health.

Repeat relevant tests if you change BIOS memory profiles, cooling,
GPU drivers or significant hardware before delivery.

## 6. Logs and acceptance criteria

Each invocation creates a unique directory under results/. Results
are ignored by Git and root-readable only by default. They include
hardware identifiers, paths and kernel logs; review before sharing.

- summary.txt — planned allocation, test outcomes and review warnings
- cpu-*.log / ram-*.log — complete test output
- thermals.log — timestamped samples during load
- before/after sensor, EDAC, RAS, SMART, PCIe and memory snapshots
- kernel-review.txt — candidate kernel warnings during the invocation
- kernel-during.txt / kernel-before.txt — complete kernel context
- cpu.txt, dimms.txt, board.txt, pcie-tree.txt, disks.txt — inventory

View files as root, e.g. `sudo cat results/<run>/summary.txt`.

Accept only after reviewing:

- correct CPU, full RAM capacity and expected memory configuration
- complete MemTest86 passes, no errors
- stress-ng workers completed with zero failed/skipped tests and
  untrustworthy metrics; verify mode only checks supported operations
- stressapptest completed its full intended duration with PASS,
  zero incidents and zero errors (do not use -F)
- no new corrected/uncorrected EDAC errors if counters exist
- no relevant new MCE, PCIe AER, GPU reset, storage or OOM errors;
  review full RAS and journal logs, not only grep matches
- stable temperatures, no unacceptable throttling or swap pressure
- GPU test, peripheral checks and cold boot completed separately

Most consumer Ryzen systems use non-ECC RAM, and ECC reporting varies
with board and firmware. UNAVAILABLE is normal in many builds but
does not mean zero ECC errors. Userspace checking still matters.

The script stops on a failed stress command or missing RAM PASS
marker. It reports a failing result for changed observable EDAC
counters. It flags swap-out activity for review. A successful exit is
**not** an automatic hardware pass; logs and thermals require human
review. If the machine hangs or loses power, a missing completion
record is an incomplete test.

## References

- Fedora packages: https://packages.fedoraproject.org/pkgs/stress-ng/stress-ng/
- Fedora packages: https://packages.fedoraproject.org/pkgs/stressapptest/stressapptest/
- stress-ng: https://github.com/ColinIanKing/stress-ng/blob/master/QUICKSTART.md
- stressapptest: https://github.com/stressapptest/stressapptest
- systemd-inhibit: https://www.freedesktop.org/software/systemd/man/latest/systemd-inhibit.html
