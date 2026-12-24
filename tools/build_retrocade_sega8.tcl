# Gowin batch build of the Game Gear / Master System core for the Papilio Retrocade.
#
#   gw_sh.exe tools/build_retrocade_sega8.tcl        (run from the repository root)
#
# Output: impl/retrocade_sega8/pnr/sega8_retrocade.fs and .bin plus the reports.
# The rtl/sega8/smstang submodule must be initialised (pinned at 3d36b96, not edited).
# Then run papilio-works tools/retrocade/check_pins.py impl/retrocade_sega8 (every port needs an IO_LOC).

set_device GW2A-LV18PG256C8/I7 -device_version C

# console: smstang (T80, VDP, JT89 PSG, I/O) and the PCEGT machine wrapper with its mappers and EEPROM
foreach f {
    rtl/sega8/smstang/src/t80/t80_reg.v rtl/sega8/smstang/src/t80/t80_alu.v
    rtl/sega8/smstang/src/t80/t80_mcode.v rtl/sega8/smstang/src/t80/t80.v rtl/sega8/smstang/src/t80/t80s.v
    rtl/sega8/smstang/src/jt89/jt89_vol.v rtl/sega8/smstang/src/jt89/jt89_tone.v
    rtl/sega8/smstang/src/jt89/jt89_noise.v rtl/sega8/smstang/src/jt89/jt89_mixer.v
    rtl/sega8/smstang/src/jt89/jt89.v
    rtl/sega8/smstang/src/io.v rtl/sega8/smstang/src/dpram.v rtl/sega8/smstang/src/vdp_cram.v
    rtl/sega8/smstang/src/vdp_sprite_shifter.v rtl/sega8/smstang/src/vdp_sprites.v
    rtl/sega8/smstang/src/vdp_background.v rtl/sega8/smstang/src/vdp_main.v rtl/sega8/smstang/src/vdp.v
    rtl/sega8/sega8_eeprom.sv rtl/sega8/sega8_machine.sv
} { add_file -type verilog $f }

# HDMI and audio
foreach f {
    rtl/tang/dvi_tx.v rtl/tang/tmds_encoder.v rtl/tang/hdmi_audio_packetizer.sv
    rtl/tang/audio_sampler_48k.sv rtl/tang/audio_tone.v
} { add_file -type verilog $f }

# Retrocade layer
foreach f {
    rtl/retrocade/top_retrocade_sega8.sv rtl/retrocade/sega8_pll.v rtl/retrocade/sega8_video.sv
    rtl/retrocade/sega8_testpat.v rtl/retrocade/sega8_sdram16.v
    rtl/retrocade/sega8_companion.v rtl/retrocade/sega8_sysctrl.v rtl/retrocade/sega8_osd.v
    rtl/retrocade/sega8_loader.v
    rtl/retrocade/companion/mcu_spi.v rtl/retrocade/companion/hid.v rtl/retrocade/companion/sd_card.v
    rtl/retrocade/companion/sd_rw.v rtl/retrocade/companion/sdcmd_ctrl.v rtl/retrocade/companion/sector_dpram.v
} { add_file -type verilog $f }

add_file -type cst constraints/retrocade/sega8.cst
add_file -type sdc constraints/retrocade/sega8.sdc

set_option -output_base_name sega8_retrocade
set_option -top_module top_retrocade_sega8
set_option -verilog_std sysv2017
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
set_option -gen_sdf 0

run all
