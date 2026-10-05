#!/bin/bash

# Sampler for kata instance failures: watches every plausible resource
# limit while a kata test runs, so the failure point can be correlated
# with a specific counter hitting its ceiling.
#
# Usage: katawatch.sh [-i SECONDS] [-o FILE]
#   -i    sample interval (default: 1s)
#   -o    output CSV (default: results/katawatch_<date>.csv)
#
# Run it alongside the test, e.g.:
#   ./katawatch.sh &
#   ./latencytest.sh -b kata -m 50
#
# Counters and their ceilings on this hardware:
#   inotify_all    system-wide inotify instances
#   inotify_root   root-owned inotify instances (limit: fs.inotify.max_user_instances)
#   mem_used_mb    total RAM in use                (~50 GB test budget)
#   ctrd_fds       containerd open fds             (LimitNOFILE)
#   n_pids      system pid count            (kernel.pid_max)
#   n_shim/n_virtiofsd/n_qemu  kata process triples per VM

if [ $0 != "-bash" ] ; then
    pushd "$(dirname "$0")" > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null 2>&1
fi

RESULTSDIR=${WORKDIR}/../results
mkdir -p ${RESULTSDIR}
RUNDATE=$(date +%Y%m%d-%H%M%S)

INTERVAL=1
OUTFILE=${RESULTSDIR}/katawatch_${RUNDATE}.csv

while getopts "i:o:h" opt; do
    case $opt in
        i) INTERVAL=$OPTARG ;;
        o) OUTFILE=$OPTARG ;;
        h) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
    esac
done

INOTIFY_MAX=$(sysctl -n fs.inotify.max_user_instances)
MEMTOTAL_MB=$(free -m | awk '/^Mem:/{print $2}')
CTRD_PID=$(systemctl show -p MainPID --value containerd)
LIMIT_INOTIFY=${INOTIFY_MAX}
LIMIT_MEM_MB=$(( MEMTOTAL_MB ))

echo "katawatch: sampling every ${INTERVAL}s -> ${OUTFILE}"
echo "katawatch: inotify instance limit: ${LIMIT_INOTIFY}, total RAM: ${MEMTOTAL_MB} MB"
echo "timestamp,n_shim,n_virtiofsd,n_qemu,inotify_all,inotify_root,mem_used_mb,ctrd_fds,n_pids" > "${OUTFILE}"

while true; do
    n_shim=$(pgrep -c -f 'containerd-shim-kata-v2' || true)
    n_virtiofsd=$(pgrep -c -f 'kata/libexec/virtiofsd' || true)
    n_qemu=$(pgrep -c -f 'kata/bin/qemu-system-x86_64' || true)

    # inotify: system-wide count, and the per-root count (the limit that
    # actually bites — shims and virtiofsd run as root, and
    # fs.inotify.max_user_instances is charged per real user id)
    inotify_all=$(sudo find /proc/[0-9]*/fd -lname anon_inode:inotify 2>/dev/null | wc -l)
    inotify_root=$(sudo find /proc/[0-9]*/fd -lname anon_inode:inotify -uid 0 2>/dev/null | wc -l)

    mem_used_mb=$(free -m | awk '/^Mem:/{print $3}')

    ctrd_fds=0
    if [[ -n "${CTRD_PID}" && "${CTRD_PID}" != "0" ]]; then
        ctrd_fds=$(sudo ls /proc/${CTRD_PID}/fd 2>/dev/null | wc -l)
    fi

    n_pids=$(ps -e --no-headers | wc -l)

    echo "$(date +%H:%M:%S),${n_shim:-0},${n_virtiofsd:-0},${n_qemu:-0},${inotify_all:-0},${inotify_root:-0},${mem_used_mb},${ctrd_fds},${n_pids}" >> "${OUTFILE}"

    sleep ${INTERVAL}
done
