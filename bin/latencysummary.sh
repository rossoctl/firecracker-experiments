#!/bin/bash

# latencysummary: aggregate accepted latencytest results into a single
# multi-category bar chart.
#
# For each backend, the LAST data row of its accepted latencytest output
# is used -- the step with the largest N (and therefore the highest RAM
# load) that the backend reached before the memory ladder stopped it.
# Backends stop at different N (fc: 7290, others: 810), so this is a
# worst-case / peak-load comparison, not an equal-N comparison.
#
# Chart: logarithmic y-axis, x-axis = lifecycle phase, bars clustered by
# backend. Output is a .dat/.gnuplot/.png triple in results/, following
# the same conventions as poptest and concurrencytest.

set -euo pipefail

if [ "$0" != "-bash" ] ; then
    pushd "$(dirname "$0")" > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ "$0" != "-bash" ] ; then
    popd > /dev/null 2>&1
fi

RESULTSDIR=${WORKDIR}/../results
ACCEPTEDDIR=${RESULTSDIR}/accepted
RUNDATE=$(date +%Y%m%d-%H%M%S)

# backends in display order; the accepted files are named
# latencytest_<backend>_<date>.txt
BACKENDS="fc qemu smolvm kata gvisor e2b"

OUTBASE=${RESULTSDIR}/latencysummary_${RUNDATE}
DATFILE=${OUTBASE}.dat
GPLFILE=${OUTBASE}.gnuplot
PNGFILE=${OUTBASE}.png

# ───────────────────────────────────────────────────────────
# Extract the last data row from each accepted latencytest output.
# Rows look like:
#   |   270|        22|    463929|        33|  1283430|    324912|        36|      3998|*|
# Fields: N stor_prov fc_crt fc_resume fc_wait fc_del stor_del memuse
# ───────────────────────────────────────────────────────────

declare -A ROWS
for b in ${BACKENDS}
do
    # `|| true` keeps set -e + pipefail from aborting on a backend with
    # no accepted results (ls exits 2 on the unmatched glob)
    f=$(ls -t ${ACCEPTEDDIR}/latencytest_${b}_*.txt 2>/dev/null | head -1 || true)
    if [ -z "${f}" ] ; then
        echo "latencysummary: no accepted output for backend '${b}' — skipping" >&2
        continue
    fi
    ROWS[${b}]=$(grep -E '^\| *[0-9]' "${f}" | tail -1)
    N=$(echo "${ROWS[${b}]}" | awk -F'|' '{ gsub(/ /, "", $2); print $2 }')
    echo "latencysummary: ${b}: using N=${N} from $(basename ${f})"
done

# ───────────────────────────────────────────────────────────
# Build the .dat: one row per phase, one column per backend.
# gnuplot bar-chart layout: column 1 is the phase index (x), columns
# 2..n+1 are the per-backend values (µs per VM).
# ───────────────────────────────────────────────────────────

# phase labels use dashes, not underscores: the terminal is in enhanced
# text mode, where a bare "_" starts a subscript
PHASES="stor-prov fc-crt fc-resume fc-wait fc-del stor-del"
NPHASES=$(echo ${PHASES} | wc -w)
# field position of each phase in the parsed row (after awk -F'|')
# $2=N $3=stor_prov $4=fc_crt $5=fc_resume $6=fc_wait $7=fc_del $8=stor_del
PHASE_FIELDS="3 4 5 6 7 8"

echo "# per-VM latency (µs) at peak load (last ladder step of each backend)" > ${DATFILE}
printf "# %-10s" "phase" >> ${DATFILE}
for b in ${BACKENDS} ; do printf "%12s" "${b}" >> ${DATFILE} ; done
echo >> ${DATFILE}

phase_no=0
for phase in ${PHASES}
do
    phase_no=$(( phase_no + 1 ))
    field=$(echo ${PHASE_FIELDS} | cut -d' ' -f ${phase_no})
    printf "%-12s" "${phase}" >> ${DATFILE}
    for b in ${BACKENDS}
    do
        [ -z "${ROWS[${b}]:-}" ] && { printf "%12s" "-" >> ${DATFILE} ; continue ; }
        val=$(echo "${ROWS[${b}]}" | awk -F'|' -v fld=${field} '{ gsub(/ /, "", $fld); print $fld }')
        printf "%12s" "${val}" >> ${DATFILE}
    done
    echo >> ${DATFILE}
done

echo "latencysummary: data written to ${DATFILE}"

# ───────────────────────────────────────────────────────────
# gnuplot: clustered-by-backend bars, log y, x = phase.
# Idiomatic histogram cluster: one plot clause per backend column,
# xtic(1) pulls the phase names from column 1 as category labels.
# ───────────────────────────────────────────────────────────

cat > ${GPLFILE} <<EOF
set terminal pngcairo size 1000,550 enhanced font "sans,11"
set output "${PNGFILE}"

set title "Per-VM lifecycle latency at peak load (last ladder step per backend)"
set xlabel "Lifecycle phase"
set ylabel "Latency per VM (µs, log scale)"
set grid

set logscale y 10
set yrange [10:10000000]

set style data histogram
set style histogram cluster gap 2
set style fill solid 0.6 border lt -1
set key top left
EOF

# plot line per backend: column idx+2, with the backend's final N in the title
colors=("#4488cc" "#cc2222" "#22aa44" "#cc8800" "#8844cc" "#00aaaa")
idx=0
plotcmd=""
for b in ${BACKENDS}
do
    [ -z "${ROWS[${b}]:-}" ] && continue
    n=$(echo "${ROWS[${b}]}" | awk -F'|' '{ gsub(/ /, "", $2); print $2 }')
    col=$(( idx + 2 ))
    c=${colors[$(( idx % ${#colors[@]} ))]}
    sep=","; [ ${idx} -eq 0 ] && sep=""
    plotcmd="${plotcmd}${sep} \"${DATFILE}\" using ${col}:xtic(1) title \"${b} (N=${n})\" lc rgb \"${c}\""
    idx=$(( idx + 1 ))
done

echo "plot ${plotcmd}" >> ${GPLFILE}

gnuplot ${GPLFILE}
echo "latencysummary: chart written to ${PNGFILE}"
