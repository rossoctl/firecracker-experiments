set terminal pngcairo size 1000,600 enhanced font "sans,12"
set output "/home/galmasi/repo/gheorghe/firecracker-tests/results/accepted/poptest_combined.png"

set title "VM Boot Latency vs Population — Firecracker / QEMU / smolvm / kata / gVisor"
set xlabel "Number of VMs"
set ylabel "Mean Latency (ms)"
set grid
set key top right
set yrange [0:800]

set style fill transparent solid 0.20 noborder

fc   = "/home/galmasi/repo/gheorghe/firecracker-tests/results/accepted/poptest_fc_20260930-120553_data.dat"
qemu = "/home/galmasi/repo/gheorghe/firecracker-tests/results/accepted/poptest_qemu_20260930-124105_data.dat"
smol = "/home/galmasi/repo/gheorghe/firecracker-tests/results/accepted/poptest_smol_20260930-171759_data.dat"
# final dat, written by poptest.sh when the run concluded
kata   = "/home/galmasi/repo/gheorghe/firecracker-tests/results/accepted/poptest_kata_20261005-202128_data.dat"
gvisor = "/home/galmasi/repo/gheorghe/firecracker-tests/results/accepted/poptest_gvisor_20261005-145927_data.dat"

# p10–p90 bands (latency in us, convert to ms by dividing by 1000)
plot fc   using 1:($3/1000):($4/1000) with filledcurves title "FC p10–p90"     lc rgb "#4488cc", \
     fc   using 1:($2/1000) with linespoints  title "Firecracker mean" lw 2 pt 7 ps 0.9 lc rgb "#2255aa", \
     qemu using 1:($3/1000):($4/1000) with filledcurves title "QEMU p10–p90"   lc rgb "#cc8844", \
     qemu using 1:($2/1000) with linespoints  title "QEMU mean"        lw 2 pt 9 ps 0.9 lc rgb "#cc4400", \
     smol using 1:($3/1000):($4/1000) with filledcurves title "smolvm p10–p90" lc rgb "#44cc88", \
     smol using 1:($2/1000) with linespoints  title "smolvm mean"      lw 2 pt 5 ps 0.9 lc rgb "#228844", \
     kata using 1:($3/1000):($4/1000) with filledcurves title "kata p10–p90" lc rgb "#bb77dd", \
     kata using 1:($2/1000) with linespoints  title "kata mean"      lw 2 pt 13 ps 0.9 lc rgb "#8833aa", \
     gvisor using 1:($3/1000):($4/1000) with filledcurves title "gVisor p10–p90" lc rgb "#dd7777", \
     gvisor using 1:($2/1000) with linespoints  title "gVisor mean"      lw 2 pt 11 ps 0.9 lc rgb "#cc2222"
