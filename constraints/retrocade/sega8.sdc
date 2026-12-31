# Timing constraints for the Game Gear / Master System core on the Papilio Retrocade
#
#   sys_clk     27.00 MHz   board crystal
#   mclk        26.870 MHz  console, loader, SDRAM controller (clocks/main CLKOUTD)
#   clk_sdram   26.870 MHz  SDRAM chip clock, mclk inverted (180 degrees) at port O_sdram_clk
#   clk_serial 155.25  MHz  TMDS serial clock (clocks/video CLKOUT)
#   clk_pixel   31.05  MHz  HDMI pixel clock (CLKDIV /5)
create_clock -name sys_clk -period 37.037 [get_ports {sys_clk}]
create_generated_clock -name mclk -source [get_ports {sys_clk}] -multiply_by 207 -divide_by 208 [get_pins {clocks/main/CLKOUTD}]
create_generated_clock -name clk_sdram -source [get_pins {clocks/main/CLKOUTD}] -edges {2 3 4} [get_ports {O_sdram_clk}]
create_generated_clock -name clk_serial -source [get_ports {sys_clk}] -multiply_by 23 -divide_by 4 [get_pins {clocks/video/CLKOUT}]
create_generated_clock -name clk_pixel -source [get_pins {clocks/video/CLKOUT}] -divide_by 5 [get_pins {clocks/pixels/CLKOUT}]
# ESP32-S3 SPI clock into mcu_spi (own domain, 40 MHz upper bound)
create_clock -name mcu_clk -period 25.000 [get_ports {mcu_clk}]
set_clock_groups -asynchronous -group [get_clocks {sys_clk}] -group [get_clocks {mclk clk_sdram}] -group [get_clocks {clk_serial clk_pixel}] -group [get_clocks {mcu_clk}]

# The ESP32 SPI bus is sampled through synchronisers in mcu_spi
set_false_path -from [get_ports {mcu_clk}]
set_false_path -from [get_ports {mcu_ss}]
set_false_path -from [get_ports {mcu_din}]
# The SD card answers in the sd_clk domain this design generates; there is no launch clock for these.
set_false_path -from [get_ports {sdcmd}]
set_false_path -from [get_ports {sddat[*]}]

set_input_delay -clock clk_sdram -max 5.5 [get_ports {IO_sdram_dq[*]}]
set_input_delay -clock clk_sdram -min 1.5 [get_ports {IO_sdram_dq[*]}]
set_output_delay -clock clk_sdram -max 2.0 [get_ports {IO_sdram_dq[*] O_sdram_addr[*] O_sdram_ba[*] O_sdram_dqm[*] O_sdram_cs_n O_sdram_cas_n O_sdram_ras_n O_sdram_wen_n}]
set_output_delay -clock clk_sdram -min -1.0 [get_ports {IO_sdram_dq[*] O_sdram_addr[*] O_sdram_ba[*] O_sdram_dqm[*] O_sdram_cs_n O_sdram_cas_n O_sdram_ras_n O_sdram_wen_n}]
# HDMI serialiser reset: the synchronised reset is released once, long before the first picture, and
# the OSER10 RESET recovery check is only a half clk_serial cycle that placement cannot always meet.
# The picture is verified on the board; the path is not a data path.
set_false_path -to [get_pins {video/ser0/RESET video/ser1/RESET video/ser2/RESET}]
report_timing -setup -max_paths 50 -max_common_paths 1
report_timing -hold -max_paths 25 -max_common_paths 1
