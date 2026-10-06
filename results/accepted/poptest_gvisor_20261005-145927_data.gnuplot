set terminal pngcairo size 900,500 enhanced font "sans,11"
set output "/home/galmasi/fctest/bin/../results/poptest_gvisor_20261005-145927_data.png"

set title "Latency vs Population"
set xlabel "Population (bucket midpoint)"
set ylabel "Latency (μs)"
set grid
set key top left

set style fill transparent solid 0.25 noborder

plot "/home/galmasi/fctest/bin/../results/poptest_gvisor_20261005-145927_data.dat" using 1:3:4 with filledcurves title "p10–p90 band" lc rgb "#4488cc", \
     "/home/galmasi/fctest/bin/../results/poptest_gvisor_20261005-145927_data.dat" using 1:2 with linespoints title "mean" lw 2 pt 7 ps 0.8 lc rgb "#cc2222"
