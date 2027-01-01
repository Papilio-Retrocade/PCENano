#!/bin/bash
# args: mode N L
cd /c/development/PCENano-ddr3
F="--std=08 -fsynopsys -frelaxed --workdir=/tmp/pcew"
ghdl -r $F tb_vdc_ddr3_latency -gMODE_SEL=$1 -gCAP_DELAY=$2 -gDUT_LAT=$3 --assert-level=error --ieee-asserts=disable > /tmp/pcew/logs/m$1_n$2_l$3.log 2>&1
echo "m$1 N=$2 L=$3 done"
