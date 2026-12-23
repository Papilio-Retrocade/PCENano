# Gowin batch build of the PC Engine / SuperGrafx core for the Papilio Retrocade.
#
#   gw_sh.exe tools/build_retrocade.tcl        (run from the repository root)
#
# Output: impl/retrocade/pnr/pce_retrocade.fs plus the reports.
# Optional: -pll_phase is not a parameter here; change SDRAM_PHASE in top_retrocade.v.

set_device GW2A-LV18PG256C8/I7 -device_version C

# console (VHDL)
foreach f {
    rtl/pce/HUC6280/AddSubBCD.vhd rtl/pce/HUC6280/HUC6280.vhd rtl/pce/HUC6280/HUC6280_AG.vhd
    rtl/pce/HUC6280/HUC6280_ALU.vhd rtl/pce/HUC6280/HUC6280_CPU.vhd rtl/pce/HUC6280/HUC6280_MC.vhd
    rtl/pce/HUC6280/HUC6280_PKG.vhd rtl/pce/HUC6280/psg.vhd rtl/pce/HUC6280/psg_mixer.vhd
    rtl/pce/dpram.vhd rtl/pce/dpram_ip.vhd rtl/pce/dpram_ip_9x10.vhd rtl/pce/CEGen.vhd
    rtl/pce/cd/cd.vhd rtl/pce/cd/SCSI.vhd rtl/pce/cd/SCSI_FIFO.vhd rtl/pce/cd/MSM5205.vhd rtl/pce/cd/CDDA_FIFO.vhd
    rtl/pce/huc6202.vhd rtl/pce/huc6260.vhd rtl/pce/huc6270.vhd rtl/pce/mem_init_pkg.vhd
    rtl/pce/pce_top_extram.vhd rtl/tang/pce_core.vhd
} { add_file -type vhdl $f }

# video, audio, HDMI, pad
foreach f {
    rtl/pce/arcade.sv rtl/pce/cheatcodes.sv rtl/pce/color_mix.sv
    rtl/tang/audio_tone.v rtl/tang/audio_sampler_48k.sv rtl/tang/dvi_tx.v
    rtl/tang/hdmi_audio_packetizer.sv rtl/tang/tmds_encoder.v rtl/tang/video_scandoubler.v
    rtl/tang/pce_pad.v
    src/gowin_dp/gowin_dpb_line.v src/gowin_dp/gowin_dpb_sat.v
} { add_file -type verilog $f }

# Retrocade layer
foreach f {
    rtl/retrocade/top_retrocade.v rtl/retrocade/pll_clocks.v
    rtl/retrocade/pce_sdram_ctrl_16.v
    rtl/retrocade/pce_companion.v rtl/retrocade/pce_sysctrl.v rtl/retrocade/pce_osd.v rtl/retrocade/pce_loader.v
    rtl/retrocade/companion/mcu_spi.v rtl/retrocade/companion/hid.v rtl/retrocade/companion/sd_card.v
    rtl/retrocade/companion/sd_rw.v rtl/retrocade/companion/sdcmd_ctrl.v rtl/retrocade/companion/sector_dpram.v
} { add_file -type verilog $f }

add_file -type cst constraints/retrocade/pce.cst
add_file -type sdc constraints/retrocade/pce.sdc

set_option -output_base_name pce_retrocade
set_option -top_module top_retrocade
set_option -verilog_std sysv2017
set_option -vhdl_std vhd2019
set_option -place_option 1
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -use_i2c_as_gpio 1
set_option -use_cpu_as_gpio 1
set_option -bit_format bin
set_option -gen_text_timing_rpt 1
set_option -rw_check_on_ram 1

run all
