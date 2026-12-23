# Timing constraints for PC Engine / SuperGrafx on the Papilio Retrocade
#
#   sys_clk    27.00 MHz  board crystal
#   clk_mem    86.40 MHz  SDRAM controller        (pll_main CLKOUT)
#   clk_sys    43.20 MHz  console logic           (pll_main CLKOUTD /2)
#   clk_sdram  86.40 MHz  SDRAM pin clock, phase  (pll_main CLKOUTP)
#   clk_pix5  129.60 MHz  TMDS serial clock       (pll_hdmi CLKOUT)
#   clk_pix    25.92 MHz  HDMI pixel clock        (CLKDIV /5)

create_clock -name sys_clk   -period 37.037 [get_ports {sys_clk}]

create_clock -name clk_sys   -period 23.148 [get_nets {clk_sys}]
create_clock -name clk_mem   -period 11.574 [get_nets {clk_mem}]
create_clock -name clk_sdram -period 11.574 [get_pins {u_pll_main/rpll_inst/CLKOUTP}]
create_clock -name clk_pix5  -period 7.716  [get_nets {clk_pix5}]
create_clock -name clk_pix   -period 38.580 [get_nets {clk_pix}]
# ESP32-S3 SPI clock into mcu_spi (own domain, 40 MHz upper bound)
create_clock -name mcu_clk   -period 25.000 [get_ports {mcu_clk}]

set_clock_groups -asynchronous -group [get_clocks {sys_clk}] -group [get_clocks {clk_sys clk_mem clk_sdram}] -group [get_clocks {clk_pix5 clk_pix}] -group [get_clocks {mcu_clk}]

# Asynchronous inputs: the ESP32 SPI bus is sampled through synchronisers in mcu_spi
set_false_path -from [get_ports {mcu_clk}]
set_false_path -from [get_ports {mcu_ss}]
set_false_path -from [get_ports {mcu_din}]

# The SD card answers in the sd_clk domain this design generates; there is no launch clock for these.
set_false_path -from [get_ports {sdcmd}]
set_false_path -from [get_ports {sddat[*]}]

report_timing -setup -max_paths 100 -max_common_paths 1
report_timing -hold  -max_paths 25 -max_common_paths 1
