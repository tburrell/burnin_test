#!/usr/bin/env bash
# Fedora desktop acceptance testing. No destructive disk tests or BIOS changes.
set -Eeuo pipefail
export LC_ALL=C
umask 077

usage() {
    cat <<'HELP'
Usage: sudo ./burnin.sh MODE [OPTIONS]
Modes:
  baseline          Inventory only
  quick             CPU and RAM shakedowns (300 seconds each)
  cpu               Verified CPU stress (default 3600 seconds)
  ram               Memory integrity stress (default 43200 seconds)
  all               CPU shakedown, CPU extended, RAM shakedown, RAM extended
Options:
  --workers N       CPU and RAM worker count (default: nproc)
  --cpu-seconds N   Extended CPU duration, in seconds
  --ram-seconds N   Extended memory duration, in seconds
  --ram-mib N       Explicit memory allocation, MiB (otherwise auto)
  --reserve-mib N   Minimum free/available memory headroom (default: 4096)
  --sample-seconds N  Sensor sampling interval (default: 15)
  --help             Show this help
HELP
}
die() { echo "ERROR: $*" >&2; exit 1; }
positive() { [[ $2 =~ ^[1-9][0-9]{0,8}$ ]] || die "$1 must be a positive integer (no leading zeroes)."; }
mode=${1:-}
case "$mode" in -h|--help|"") usage; exit 0;; baseline|quick|cpu|ram|all) shift;; *) usage; exit 2;; esac
workers=$(nproc)
cpu_seconds=3600
ram_seconds=43200
ram_mib=0
reserve_mib=4096
sample_seconds=15
while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0;;
        --workers|--cpu-seconds|--ram-seconds|--ram-mib|--reserve-mib|--sample-seconds)
            (( $# >= 2 )) || die "Missing value for $1"
            positive "$1" "$2"
            case "$1" in
                --workers) workers=$2;;
                --cpu-seconds) cpu_seconds=$2;;
                --ram-seconds) ram_seconds=$2;;
                --ram-mib) ram_mib=$2;;
                --reserve-mib) reserve_mib=$2;;
                --sample-seconds) sample_seconds=$2;;
            esac
            shift 2;;
        *) die "Unknown option: $1";;
    esac
done
(( EUID == 0 )) || die "Run with sudo for hardware telemetry and memory testing."
(( workers <= $(nproc) )) || die "Workers exceed available logical CPUs."
(( reserve_mib >= 2048 )) || die "Reserve at least 2048 MiB for Fedora."
for cmd in sensors lsblk lspci journalctl dmidecode; do
    command -v "$cmd" >/dev/null || die "Missing $cmd; run install.sh."
done
case "$mode" in cpu|quick|all) command -v stress-ng >/dev/null || die "Missing stress-ng.";; esac
case "$mode" in ram|quick|all) command -v stressapptest >/dev/null || die "Missing stressapptest.";; esac

base_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mkdir -p "$base_dir/results"
out=$(mktemp -d "$base_dir/results/$(date +%Y%m%d-%H%M%S)-$mode-XXXXXX")
start=$(date '+%Y-%m-%d %H:%M:%S')
summary="$out/summary.txt"
monitor_pid=
note() { printf '%s\n' "$*" | tee -a "$summary"; }
capture() {
    local file=$1 rc=0
    shift
    "$@" >"$out/$file" 2>&1 || rc=$?
    if (( rc != 0 )); then
        printf '\n[command exit status: %d]\n' "$rc" >>"$out/$file"
    fi
    return 0
}
edac() {
    local f
    local files=(/sys/devices/system/edac/mc/mc[0-9]*/{ce,ue}_count)
    for f in "${files[@]}"; do
        [[ -r $f ]] && printf '%s: %s\n' "$f" "$(cat "$f")"
    done
    return 0
}
edac_snapshot() {
    edac
    return 0
}
snapshot() {
    local tag=$1 disk type
    capture "$tag-sensors.txt" sensors
    capture "$tag-memory.txt" free -h
    capture "$tag-vmstat.txt" cat /proc/vmstat
    capture "$tag-edac.txt" edac_snapshot
    if [[ ! -s "$out/$tag-edac.txt" ]]; then
        echo "UNAVAILABLE: no EDAC controller counters exposed" >"$out/$tag-edac.txt"
    fi
    if command -v ras-mc-ctl >/dev/null; then
        capture "$tag-ras-status.txt" ras-mc-ctl --status
        capture "$tag-ras-count.txt" ras-mc-ctl --error-count
        capture "$tag-ras-errors.txt" ras-mc-ctl --errors
    fi
    capture "$tag-pcie.txt" lspci -nnvv
    if command -v nvidia-smi >/dev/null; then
        capture "$tag-nvidia.txt" nvidia-smi -q
    fi
    if command -v smartctl >/dev/null; then
        # Read-only SMART information, no self-tests or writes.
        while read -r disk type; do
            [[ $type == disk ]] || continue
            capture "$tag-smart-${disk##*/}.txt" smartctl -a "$disk"
        done < <(lsblk -dnpo NAME,TYPE)
    fi
}
finish() {
    local rc=$?
    trap - EXIT
    set +e
    if [[ -n $monitor_pid ]]; then
        kill "$monitor_pid" 2>/dev/null
        wait "$monitor_pid" 2>/dev/null
    fi
    snapshot after
    capture kernel-during.txt journalctl -k -b --since "$start" --no-pager
    grep -Ei 'hardware error|machine check|mce:|edac|ecc|aer:|pcie bus error|badtlp|baddllp|thermal|throttl|watchdog|out of memory|oom-kill|nvrm: xid|nvme.*(reset|timeout)|i/o error' \
        "$out/kernel-during.txt" >"$out/kernel-review.txt" || true
    if [[ $mode != baseline ]]; then
        if grep -q '^UNAVAILABLE' "$out/before-edac.txt" || grep -q '^UNAVAILABLE' "$out/after-edac.txt"; then
            note "EDAC: unavailable on this platform; not equivalent to zero errors."
        elif cmp -s "$out/before-edac.txt" "$out/after-edac.txt"; then
            note "EDAC: counters unchanged; review actual values."
        else
            note "EDAC: counters changed; investigate before accepting."
            rc=1
        fi
        local before_swap after_swap
        before_swap=$(awk '$1=="pswpout"{print $2}' "$out/before-vmstat.txt")
        after_swap=$(awk '$1=="pswpout"{print $2}' "$out/after-vmstat.txt")
        if [[ $before_swap =~ ^[0-9]+$ && $after_swap =~ ^[0-9]+$ ]] && (( after_swap > before_swap )); then
            note "WARNING: swap-out increased; review memory pressure and rerun with more headroom if needed."
        fi
    fi
    note "Review kernel-review.txt, full kernel log, RAS/EDAC, SMART and temperatures."
    if (( rc == 0 )); then
        note "RESULT: requested commands completed; manual hardware review still required."
    else
        note "RESULT: test failed, was interrupted, or EDAC changed (exit $rc)."
    fi
    note "Logs: $out"
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

note "Started: $start | mode: $mode | workers: $workers"
note "CPU duration: ${cpu_seconds}s | RAM duration: ${ram_seconds}s | minimum reserve: ${reserve_mib} MiB"
capture os.txt cat /etc/os-release
capture kernel.txt uname -a
capture cpu.txt lscpu
capture numa.txt numactl --hardware
capture dimms.txt dmidecode -t memory
capture board.txt dmidecode -t baseboard
capture disks.txt lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,FSTYPE,MOUNTPOINTS
capture pcie-tree.txt lspci -tv
capture kernel-before.txt journalctl -k -b --no-pager
capture package-versions.txt rpm -q stress-ng stressapptest lm_sensors rasdaemon
snapshot before
[[ $mode != baseline ]] || exit 0

# A sensor sampling failure should not silently prevent later samples.
(
    while :; do
        printf '\n=== %s ===\n' "$(date --iso-8601=seconds)"
        sensors || true
        if command -v nvidia-smi >/dev/null; then
            nvidia-smi --query-gpu=temperature.gpu,utilization.gpu,power.draw,pcie.link.gen.current,pcie.link.width.current --format=csv,noheader || true
        fi
        sleep "$sample_seconds"
    done
) >"$out/thermals.log" 2>&1 &
monitor_pid=$!

run_cpu() {
    local label=$1 seconds=$2
    note "CPU $label: $workers workers for ${seconds}s"
    if stress-ng --cpu "$workers" --cpu-method all --verify \
        --timeout "${seconds}s" --metrics-brief 2>&1 | tee "$out/cpu-$label.log"; then
        note "CPU $label: command completed successfully."
    else
        die "CPU $label failed; subsequent tests not started."
    fi
}
run_ram() {
    local label=$1 seconds=$2 available total reserve alloc
    available=$(awk '$1=="MemAvailable:"{print int($2/1024)}' /proc/meminfo)
    total=$(awk '$1=="MemTotal:"{print int($2/1024)}' /proc/meminfo)
    [[ $available =~ ^[0-9]+$ && $total =~ ^[0-9]+$ ]] || die "Cannot determine available memory."
    reserve=$reserve_mib
    # Leave at least 10% of installed RAM free as well as the configured reserve.
    (( total / 10 > reserve )) && reserve=$((total / 10))
    alloc=$((available - reserve))
    if (( ram_mib > 0 )); then
        (( ram_mib <= alloc )) || die "Requested RAM exceeds safe allocation ($alloc MiB)."
        alloc=$ram_mib
    fi
    (( alloc >= 512 )) || die "Insufficient available memory with required headroom."
    note "RAM $label: $alloc MiB, $workers workers, ${seconds}s (available $available MiB; reserve $reserve MiB)"
    # Do not use -F: transaction integrity checking must remain enabled.
    if stressapptest -M "$alloc" -s "$seconds" -m "$workers" -W 2>&1 | tee "$out/ram-$label.log"; then
        grep -q 'Status: PASS' "$out/ram-$label.log" || die "RAM $label did not report PASS."
        note "RAM $label: PASS reported; verify independent error telemetry."
    else
        die "RAM $label failed; subsequent tests not started."
    fi
}
case "$mode" in
    quick) run_cpu quick 300; run_ram quick 300;;
    cpu) run_cpu extended "$cpu_seconds";;
    ram) run_ram extended "$ram_seconds";;
    all) run_cpu quick 300; run_cpu extended "$cpu_seconds"; run_ram quick 300; run_ram extended "$ram_seconds";;
esac
