#!/bin/bash
# Sweep of tb_vdc_ddr3_latency: dot clock mode x CAP_DELAY, memory latency = CAP_DELAY + 3 clk_sys.
# Needs ghdl and 8 cores (each run is 3 to 8 minutes). Logs in /tmp/pcew/logs.
# Usage: sim/run_ddr3_latency_sweep.sh   (from the repository root)
set -e
W=/tmp/pcew; mkdir -p $W/logs
F="--std=08 -fsynopsys -frelaxed --workdir=$W"
ghdl -a $F rtl/pce/mem_init_pkg.vhd rtl/pce/dpram.vhd sim/gowin_dp_sim.vhd rtl/pce/dpram_ip.vhd \
  rtl/pce/dpram_ip_9x10.vhd rtl/pce/huc6260.vhd rtl/pce/huc6270.vhd sim/tb_vdc_ddr3_latency.vhd
ghdl -e $F tb_vdc_ddr3_latency
cp sim/run_ddr3_latency_sweep_job.sh $W/run1.sh; chmod +x $W/run1.sh
for m in 3 2 1 4; do for n in 2 3 4 5 6 7 8; do echo "$m $n $((n+3))"; done; done | xargs -P 8 -L 1 $W/run1.sh
grep -H -E "dot clock:|PASSED|FAILED" $W/logs/*.log | sed 's/.*logs\///' | grep -v "pixel mismatch"
