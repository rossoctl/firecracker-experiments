set terminal pngcairo size 900,500 enhanced font "sans,11"
set output "/home/galmasi/fctest/bin/../results/concurrencytest_gvisor_20261005-151820_summary_latency.png"

set title "Per-Operation Latency vs Concurrency"
set xlabel "Concurrent threads"
set ylabel "Mean latency (ms)"
set grid
set key top left

set logscale x 2
set xtics auto

plot "/home/galmasi/fctest/bin/../results/concurrencytest_gvisor_20261005-151820_summary_latency.dat" using 1:2 with linespoints title "storage provision" lw 2 pt 7 ps 0.8 lc rgb "#4488cc", \
     "/home/galmasi/fctest/bin/../results/concurrencytest_gvisor_20261005-151820_summary_latency.dat" using 1:3 with linespoints title "VM create+resume"  lw 2 pt 9 ps 0.8 lc rgb "#cc2222", \
     "/home/galmasi/fctest/bin/../results/concurrencytest_gvisor_20261005-151820_summary_latency.dat" using 1:4 with linespoints title "VM wait+destroy"   lw 2 pt 5 ps 0.8 lc rgb "#22aa44", \
     "/home/galmasi/fctest/bin/../results/concurrencytest_gvisor_20261005-151820_summary_latency.dat" using 1:5 with linespoints title "storage deprov"    lw 2 pt 3 ps 0.8 lc rgb "#cc8800"
