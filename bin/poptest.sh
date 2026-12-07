#!/bin/bash

# Population test: Poisson arrival/departure simulation for measuring
# processing latencies as a function of current population.
#
# Processes are numbered 1..N (physical limit). At any time, each is
# either "alive" or "dead". Arrivals bring dead processes alive;
# departures kill live ones. Both events follow independent Poisson
# processes whose rates can be tuned to control the average population.
#
# The user must supply do_arrival() and do_departure() (see stubs below).

set -euo pipefail

if [ "$0" != "-bash" ] ; then
    pushd "$(dirname "$0")" > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ "$0" != "-bash" ] ; then
    popd > /dev/null 2>&1
fi


export SNAPSHOTDIR=${WORKDIR}/../snapshots

# ───────────────────────────────────────────────────────────
# Configuration (override via environment or command-line)
# ───────────────────────────────────────────────────────────
RESULTSDIR=${WORKDIR}/../results
mkdir -p ${RESULTSDIR}
RUNDATE=$(date +%Y%m%d-%H%M%S)

BACKEND=${BACKEND:-fc}
MAX_PROCESSES=${MAX_PROCESSES:-5000}          # N: physical limit on processes
ARRIVAL_RATE=${ARRIVAL_RATE:-2.0}            # λ_a: mean arrivals per second
DEPARTURE_RATE=${DEPARTURE_RATE:-2.0}        # λ_d: mean departures per second
DURATION=${DURATION:-60}                     # seconds to run the experiment
SEED=${SEED:-$$}                             # RNG seed (PID by default)

# ───────────────────────────────────────────────────────────
# Process state tracking
#   ALIVE[i]=1 for live processes, DEAD[i]=1 for dead ones.
# ───────────────────────────────────────────────────────────
declare -A ALIVE DEAD
POPULATION=0

function init_state() {
    POPULATION=0
    ALIVE=()
    DEAD=()
    for ((i = 1; i <= MAX_PROCESSES; i++)); do
        DEAD[$i]=1
    done
}

function mark_alive() {
    local p=$1
    unset 'DEAD[$p]'
    ALIVE[$p]=1
    ((POPULATION++)) || true
}

function mark_dead() {
    local p=$1
    unset 'ALIVE[$p]'
    DEAD[$p]=1
    ((POPULATION--)) || true
}

# ───────────────────────────────────────────────────────────
# Pick a random process for arrival. Returns the process number
# only if it is currently dead (eligible for arrival); returns 0
# otherwise. This gives acceptance probability (N-pop)/N.
# ───────────────────────────────────────────────────────────
function pick_for_arrival() {
    local p=$(( (RANDOM % MAX_PROCESSES) + 1 ))
    if [[ -n "${DEAD[$p]+x}" ]]; then
        echo "$p"
    else
        echo 0
    fi
}

# ───────────────────────────────────────────────────────────
# Pick a random process for departure. Returns the process number
# only if it is currently alive (eligible for departure); returns 0
# otherwise. This gives acceptance probability pop/N.
# ───────────────────────────────────────────────────────────
function pick_for_departure() {
    local p=$(( (RANDOM % MAX_PROCESSES) + 1 ))
    if [[ -n "${ALIVE[$p]+x}" ]]; then
        echo "$p"
    else
        echo 0
    fi
}

# ───────────────────────────────────────────────────────────
# Poisson inter-arrival time via inverse-CDF.
# Usage: poisson_delay <rate>
# Produces an exponentially-distributed delay (in fractional seconds).
# ───────────────────────────────────────────────────────────
function poisson_delay() {
    local rate=$1
    awk -v rate="$rate" -v seed="$((RANDOM))" '
        BEGIN {
            srand(seed)
            u = rand()
            if (u < 1e-10) u = 1e-10
            printf "%.6f\n", -log(u) / rate
        }'
}

# ───────────────────────────────────────────────────────────
# USER-SUPPLIED FUNCTIONS (stubs — fill these in)
#
# do_initialize
#   Initializes the process system
#
# do_arrival <process_number>
#   Called when process <process_number> should be brought alive.
#   Must return 0 on success.
#
# do_departure <process_number>
#   Called when process <process_number> should be torn down.
#   Must return 0 on success.
#
# do_finalize
#   cleans up
#
# ───────────────────────────────────────────────────────────

function do_initialize() {
    fc_disk_setup ${SNAPSHOTDIR}
    fc_vm_setup ${SNAPSHOTDIR}
    return 0
}


function do_arrival() {
    local vmno=$1
    fc_disk_provision ${vmno}
    fc_vm_create ${vmno}
    fc_vm_resume ${vmno}
}

function do_departure() {
    local vmno=$1
    fc_vm_wait ${vmno}
    fc_vm_destroy ${vmno}
    fc_disk_deprovision ${vmno}
}

function do_finalize() {
    fc_disk_finalize ${SNAPSHOTDIR}
    rm -rf ${SNAPSHOTDIR}/temp-*
    return 0
}


# ───────────────────────────────────────────────────────────
# USER-SUPPLIED FUNCTION (stub — fill in)
#
# collect_system_metrics
#   Called after every event. Must print a comma-separated string
#   of metric values (no trailing newline) matching the extra
#   columns declared in TIMESERIES_EXTRA_HEADERS.
#   Example: echo "3820,12.5" for free_mb,cpu_pct
# ───────────────────────────────────────────────────────────

TIMESERIES_EXTRA_HEADERS=${TIMESERIES_EXTRA_HEADERS:-""}

function collect_system_metrics() {
    # TODO: fill in system measurements
    # Example:
    #   local free_mb=$(awk '/MemAvailable/ {printf "%.0f", $2/1024}' /proc/meminfo)
    #   local cpu_pct=$(...)
    #   echo "${free_mb},${cpu_pct}"
    echo ""
}

function record_timeseries() {
    local metrics
    metrics=$(collect_system_metrics)
    if [[ -n "$metrics" ]]; then
        echo "${WALL_CLOCK},${POPULATION},${metrics}" >> "${TIMESERIESFILE}"
    else
        echo "${WALL_CLOCK},${POPULATION}" >> "${TIMESERIESFILE}"
    fi
}

# ───────────────────────────────────────────────────────────
# Event processing
# ───────────────────────────────────────────────────────────

function process_arrival() {
    local proc
    proc=$(pick_for_arrival)
    if [[ $proc -eq 0 ]]; then
        return 1
    fi

    local t0 t1 latency

    
    t0=$(date +%s%N)
    do_arrival "$proc"
    t1=$(date +%s%N)
    latency=$(((t1-t0)/1000))

    mark_alive "$proc"

    echo "${WALL_CLOCK},arrival,${proc},${POPULATION},${latency}" >> "${DATAFILE}"
    record_timeseries
    return 0
}

function process_departure() {
    local proc
    proc=$(pick_for_departure)
    if [[ $proc -eq 0 ]]; then
        return 1
    fi

    local t0 t1 latency
    t0=$(date +%s%N)
    do_departure "$proc"
    t1=$(date +%s%N)
    latency=$(((t1-t0)/1000))

    mark_dead "$proc"

    echo "${WALL_CLOCK},departure,${proc},${POPULATION},${latency}" >> "${DATAFILE}"
    record_timeseries
    return 0
}

# ───────────────────────────────────────────────────────────
# Main simulation loop
#
# Two independent Poisson clocks: one for arrivals, one for departures.
# We advance to whichever fires next, process the event, and repeat.
# ───────────────────────────────────────────────────────────

function run_simulation() {
    init_state
    RANDOM=$SEED

    # Write CSV headers
    echo "wall_clock_s,event,process_id,population,latency_us" > "${DATAFILE}"
    if [[ -n "$TIMESERIES_EXTRA_HEADERS" ]]; then
        echo "wall_clock_s,population,${TIMESERIES_EXTRA_HEADERS}" > "${TIMESERIESFILE}"
    else
        echo "wall_clock_s,population" > "${TIMESERIESFILE}"
    fi

    local sim_start
    sim_start=$(date +%s%N)

    # Schedule the first firing time for each clock
    local next_arrival next_departure
    next_arrival=$(poisson_delay "$ARRIVAL_RATE")
    next_departure=$(poisson_delay "$DEPARTURE_RATE")

    WALL_CLOCK=0.0

    echo "poptest: N=${MAX_PROCESSES}  λ_a=${ARRIVAL_RATE}  λ_d=${DEPARTURE_RATE}  duration=${DURATION}s  seed=${SEED}"
    echo "poptest: writing latency data to ${DATAFILE}"
    echo "poptest: writing time series to ${TIMESERIESFILE}"
    echo ""

    local events=0
    local arrivals=0
    local departures=0
    local skipped=0

    # initialize the process simulation
    do_initialize
    
    while true; do
        # Which event fires next?
        local fire_arrival fire_departure
        fire_arrival=$(awk "BEGIN { print ($next_arrival <= $next_departure) ? 1 : 0 }")
        fire_departure=$(awk "BEGIN { print ($next_departure <= $next_arrival) ? 1 : 0 }")

        if [[ $fire_arrival -eq 1 ]]; then
            WALL_CLOCK=$next_arrival

            # Sleep until the event should fire (real-time pacing)
            local now_ns elapsed_s sleep_s
            now_ns=$(date +%s%N)
            elapsed_s=$(awk "BEGIN { printf \"%.6f\", ($now_ns - $sim_start) / 1000000000.0 }")
            sleep_s=$(awk "BEGIN { v = $WALL_CLOCK - $elapsed_s; print (v > 0) ? v : 0 }")
            if (( $(awk "BEGIN { print ($sleep_s > 0.0001) ? 1 : 0 }") )); then
                sleep "$sleep_s"
            fi

            if process_arrival; then
                ((arrivals++)) || true
            else
                ((skipped++)) || true
            fi
            ((events++)) || true

            # Re-arm arrival clock
            local delta
            delta=$(poisson_delay "$ARRIVAL_RATE")
            next_arrival=$(awk "BEGIN { printf \"%.6f\", $WALL_CLOCK + $delta }")
        else
            WALL_CLOCK=$next_departure

            local now_ns elapsed_s sleep_s
            now_ns=$(date +%s%N)
            elapsed_s=$(awk "BEGIN { printf \"%.6f\", ($now_ns - $sim_start) / 1000000000.0 }")
            sleep_s=$(awk "BEGIN { v = $WALL_CLOCK - $elapsed_s; print (v > 0) ? v : 0 }")
            if (( $(awk "BEGIN { print ($sleep_s > 0.0001) ? 1 : 0 }") )); then
                sleep "$sleep_s"
            fi

            if process_departure; then
                ((departures++)) || true
            else
                ((skipped++)) || true
            fi
            ((events++)) || true

            local delta
            delta=$(poisson_delay "$DEPARTURE_RATE")
            next_departure=$(awk "BEGIN { printf \"%.6f\", $WALL_CLOCK + $delta }")
        fi

        # Periodic progress report (every 50 events)
        if (( events % 50 == 0 )); then
            printf "\r  t=%.1fs  pop=%d  events=%d (arr=%d dep=%d skip=%d)  " \
                "$WALL_CLOCK" "$POPULATION" "$events" "$arrivals" "$departures" "$skipped"
        fi


        # Past experiment duration?
        local done=$(awk "BEGIN { print ($WALL_CLOCK >= $DURATION) ? 1 : 0 }")
        if [[ $done -eq 1 ]]
        then
            if [[ $POPULATION -gt 0 ]]
            then
                echo "poptest: cleaning up ${POPULATION} remaining processes..."
                for p in "${!ALIVE[@]}"
                do
                    do_departure ${p} || true
                done
               echo "poptest: cleanup complete."
            fi
            break
        fi
    done

    printf "\r  t=%.1fs  pop=%d  events=%d (arr=%d dep=%d skip=%d)  \n" \
        "$WALL_CLOCK" "$POPULATION" "$events" "$arrivals" "$departures" "$skipped"

    echo ""
    echo "poptest: simulation complete. ${events} events (${arrivals} arrivals, ${departures} departures, ${skipped} skipped)."

    # Drain all alive processes so the experiment is repeatable

    do_finalize

    echo "poptest: latency data in ${DATAFILE}"
    echo "poptest: time series in ${TIMESERIESFILE}"
}

# ───────────────────────────────────────────────────────────
# Summary statistics (reads the CSV)
# ───────────────────────────────────────────────────────────

function print_summary() {
    local file=${1:-$DATAFILE}

    local popmax=$(awk -F ',' '
       NR==1 {max = 0 ; next }
       $4 > max {max = $4}
       END {print max}
    ' ${file})

    
    echo ""
    echo "=== Latency summary by population bucket ==="
    echo ""
    printf "|%8s|%6s|%8s|%12s|%12s|%12s|%12s|%12s|\n" \
        "pop_lo" "pop_hi" "count" "mean_us" "p10_us" "p50_us" "p90_us" "p99_us"
    printf "|--------|------|--------|------------|------------|------------|------------|------------|\n"


    awk -F',' -v bucketwidth=$(( popmax/10 > 0 ? popmax/10 : 1 )) '
        NR == 1 { next }
        {
            pop = $4 + 0
            latency = $5 + 0
            bucket = int(pop / bucketwidth) * bucketwidth
            sum[bucket] += latency
            count[bucket]++
            data[bucket][count[bucket]] = latency
        }
        END {
            n = asorti(count, sorted, "@ind_num_asc")
            for (si = 1; si <= n; si++) {
                b = sorted[si]
                c = count[b]
                mean = sum[b] / c

                # sort latencies within bucket for percentiles
                delete vals
                for (i = 1; i <= c; i++) vals[i] = data[b][i]
                asort(vals)

                p10 = vals[int(c * 0.10) + 1]
                p50 = vals[int(c * 0.50) + 1]
                p90 = vals[int(c * 0.90) + 1]
                p99 = vals[int(c * 0.99) + 1]

                printf "|%8d|%6d|%8d|%12.0f|%12.0f|%12.0f|%12.0f|%12.0f|\n", \
                    b, b + bucketwidth-1, c, mean, p10, p50, p90, p99
            }
        }
    ' "$file"
    echo ""
}

# ───────────────────────────────────────────────────────────
# Per-event-type breakdown
# ───────────────────────────────────────────────────────────

function print_summary_by_type() {
    local file=${1:-$DATAFILE}

    local popmax=$(awk -F ',' '
       NR==1 {max = 0 ; next }
       $4 > max {max = $4}
       END {print max}
    ' ${file})

    for evtype in arrival departure; do
        echo "=== ${evtype} latency by population bucket ==="
        echo ""
        printf "|%8s|%6s|%8s|%12s|%12s|%12s|%12s|%12s|\n" \
               "pop_lo" "pop_hi" "count" "mean_us" "p10_us" "p50_us" "p90_us" "p99_us"
        printf "|--------|------|--------|------------|------------|------------|------------|------------|\n"

        awk -F',' -v bucketwidth=$(( popmax/10 > 0 ? popmax/10 : 1 )) -v evtype="$evtype" '
            NR == 1 { next }
            $2 == evtype {
                pop = $4 + 0
                latency = $5 + 0
                bucket = int(pop / bucketwidth) * bucketwidth
                sum[bucket] += latency
                count[bucket]++
                data[bucket][count[bucket]] = latency
            }
            END {
                n = asorti(count, sorted, "@ind_num_asc")
                for (si = 1; si <= n; si++) {
                    b = sorted[si]
                    c = count[b]
                    mean = sum[b] / c
                    delete vals
                    for (i = 1; i <= c; i++) vals[i] = data[b][i]
                    asort(vals)
                    p10 = vals[int(c * 0.10) + 1]
                    p50 = vals[int(c * 0.50) + 1]
                    p90 = vals[int(c * 0.90) + 1]
                    p99 = vals[int(c * 0.99) + 1]
                    printf "|%8d|%6d|%8d|%12.0f|%12.0f|%12.0f|%12.0f|%12.0f|\n", \
                        b, b + bucketwidth-1, c, mean, p10, p50, p90, p99
                }
            }
        ' "$file"
        echo ""
    done
}

# ───────────────────────────────────────────────────────────
# Gnuplot output
# ───────────────────────────────────────────────────────────

function generate_gnuplot() {
    local file=${1:-$DATAFILE}
    local datfile="${file%.csv}.dat"
    local gpfile="${file%.csv}.gnuplot"
    local pngfile="${file%.csv}.png"

    local popmax
    popmax=$(awk -F',' '
        NR==1 { max=0; next }
        $4+0 > max { max=$4+0 }
        END { print max }
    ' "$file")

    # Write the .dat file: bucket_mid  mean  p10  p90
    awk -F',' -v bucketwidth=$(( popmax/10 > 0 ? popmax/10 : 1 )) '
        NR == 1 { next }
        {
            pop = $4 + 0
            latency = $5 + 0
            bucket = int(pop / bucketwidth) * bucketwidth
            sum[bucket] += latency
            count[bucket]++
            data[bucket][count[bucket]] = latency
        }
        END {
            n = asorti(count, sorted, "@ind_num_asc")
            print "# population_mid  mean_us  p10_us  p90_us"
            for (si = 1; si <= n; si++) {
                b = sorted[si]
                c = count[b]
                mean = sum[b] / c
                delete vals
                for (i = 1; i <= c; i++) vals[i] = data[b][i]
                asort(vals)
                p10 = vals[int(c * 0.10) + 1]
                p90 = vals[int(c * 0.90) + 1]
                mid = b + bucketwidth / 2.0
                printf "%12.1f %12.0f %12.0f %12.0f\n", mid, mean, p10, p90
            }
        }
    ' "$file" > "$datfile"

    # Write the gnuplot script
    cat > "$gpfile" <<GNUPLOT_EOF
set terminal pngcairo size 900,500 enhanced font "sans,11"
set output "${pngfile}"

set title "Latency vs Population"
set xlabel "Population (bucket midpoint)"
set ylabel "Latency (μs)"
set grid
set key top left

set style fill transparent solid 0.25 noborder

plot "${datfile}" using 1:3:4 with filledcurves title "p10–p90 band" lc rgb "#4488cc", \\
     "${datfile}" using 1:2 with linespoints title "mean" lw 2 pt 7 ps 0.8 lc rgb "#cc2222"
GNUPLOT_EOF

    echo "poptest: wrote ${datfile}"
    echo "poptest: wrote ${gpfile}"

    if command -v gnuplot &>/dev/null; then
        gnuplot "$gpfile"
        echo "poptest: wrote ${pngfile}"
    else
        echo "poptest: gnuplot not found — run: gnuplot ${gpfile}"
    fi
}

# ───────────────────────────────────────────────────────────
# Usage / CLI
# ───────────────────────────────────────────────────────────

function usage() {
    cat <<'EOF'
Usage: poptest.sh [OPTIONS]

Options:
  -b BACKEND      Backend: "fc" (default), "qemu", "kata", "smolvm", "gvisor", "e2b", "space"
  -n N            Max processes (default: 100)
  -a RATE         Arrival rate λ_a, events/sec (default: 2.0)
  -d RATE         Departure rate λ_d, events/sec (default: 2.0)
  -t SECONDS      Experiment duration (default: 60)
  -o FILE         Output CSV for latency data (default: poptest_data.csv)
  -T FILE         Output CSV for time series (default: poptest_timeseries.csv)
  -s SEED         RNG seed (default: PID)
  -r              Report only — skip simulation, process existing data files
  -h              Show this help

Steady-state population ≈ N * λ_a / (λ_a + λ_d).
To target population P out of N, set λ_a/λ_d = P/(N-P).

Examples:
  # 50 processes, target pop ~25, run for 120s
  ./poptest.sh -n 50 -a 3.0 -d 3.0 -t 120

  # 200 processes, target pop ~150 (λ_a/λ_d = 150/50 = 3), qemu backend
  ./poptest.sh -b qemu -n 200 -a 6.0 -d 2.0 -t 300
EOF
}

# ───────────────────────────────────────────────────────────
# Parse command-line arguments
# ───────────────────────────────────────────────────────────

REPORT_ONLY=0

while getopts "b:n:a:d:t:o:T:s:rh" opt; do
    case $opt in
        b) BACKEND=$OPTARG ;;
        n) MAX_PROCESSES=$OPTARG ;;
        a) ARRIVAL_RATE=$OPTARG ;;
        d) DEPARTURE_RATE=$OPTARG ;;
        t) DURATION=$OPTARG ;;
        o) DATAFILE=$OPTARG ;;
        T) TIMESERIESFILE=$OPTARG ;;
        s) SEED=$OPTARG ;;
        r) REPORT_ONLY=1 ;;
        h) usage; exit 0 ;;
        *) usage; exit 1 ;;
    esac
done

# ───────────────────────────────────────────────────────────
# Source backend implementation
# ───────────────────────────────────────────────────────────

case ${BACKEND} in
    fc)
        . ${WORKDIR}/../tp2/tp2.sh
        . ${WORKDIR}/../microvm/microvm.sh
        ;;
    qemu)
        . ${WORKDIR}/../qcow2/qcow2.sh
        . ${WORKDIR}/../qemu/qemu.sh
        ;;
    kata)
        . ${WORKDIR}/../kata/kata.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    smol*)
        . ${WORKDIR}/../smolvm/smolvm.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    gvisor)
        . ${WORKDIR}/../gvisor/gvisor.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    e2b)
        . ${WORKDIR}/../e2b/e2b.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    space)
        . ${WORKDIR}/../space/space.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    *)
        echo "poptest: unknown backend '${BACKEND}'" >&2
        exit 1
        ;;
esac

DATAFILE=${DATAFILE:-${RESULTSDIR}/poptest_${BACKEND}_${RUNDATE}_data.csv}
TIMESERIESFILE=${TIMESERIESFILE:-${RESULTSDIR}/poptest_${BACKEND}_${RUNDATE}_timeseries.csv}

# ───────────────────────────────────────────────────────────
# Run
# ───────────────────────────────────────────────────────────

if [[ $REPORT_ONLY -eq 0 ]]; then
    run_simulation
else
    if [[ ! -f "$DATAFILE" ]]; then
        echo "poptest: error: ${DATAFILE} not found (use -o to specify)" >&2
        exit 1
    fi
    echo "poptest: report-only mode, reading ${DATAFILE}"
fi
print_summary
print_summary_by_type
generate_gnuplot
