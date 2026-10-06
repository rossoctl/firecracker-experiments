set terminal pngcairo size 900,500 enhanced font "sans,11"
set output "/home/galmasi/fctest/bin/../results/concurrencytest_gvisor_20261005-151820_summary_throughput.png"

set title "VM Throughput vs Concurrency"
set xlabel "Concurrent threads"
set ylabel "Throughput (VMs/sec)"
set grid
set key top left

set logscale x 2
set xtics auto

plot "/home/galmasi/fctest/bin/../results/concurrencytest_gvisor_20261005-151820_summary_throughput.dat" using 1:2 with linespoints title "throughput" lw 2 pt 7 ps 1.0 lc rgb "#cc2222"
