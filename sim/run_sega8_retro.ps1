# Simulation of the Game Gear / Master System Retrocade core: scaler unit test and the system test
# (SD sector source -> loader -> 16-bit SDRAM model -> sega8_machine -> HDMI picture), with PCEGT's
# diagnostic cartridges. Icarus Verilog needs prepare_sega8_retro.py for the smstang sources
# (see its header). Run from anywhere; needs iverilog and vvp on PATH (or IVERILOG_BIN).
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    $dir = 'sim\gen\sega8r'
    python sim\sega8_roms.py $dir
    if ($LASTEXITCODE) { throw 'Generating the diagnostic cartridges failed.' }
    $machine = python sim\prepare_sega8_retro.py $dir
    if ($LASTEXITCODE) { throw 'Preparing the smstang sources failed.' }
    $iv = if ($env:IVERILOG_BIN) { Join-Path $env:IVERILOG_BIN 'iverilog' } else { 'iverilog' }
    $vvp = if ($env:IVERILOG_BIN) { Join-Path $env:IVERILOG_BIN 'vvp' } else { 'vvp' }
    & $iv -g2012 -s tb_sega8_video -o "$dir\video.vvp" rtl\retrocade\sega8_video.sv sim\tb_sega8_video.sv
    if ($LASTEXITCODE) { throw 'Elaborating the scaler test failed.' }
    & $vvp "$dir\video.vvp"
    if ($LASTEXITCODE) { throw 'Game Gear LCD 3x scaler test failed.' }
    $rtl = @(
        'rtl\tang\dvi_tx.v', 'rtl\tang\tmds_encoder.v', 'rtl\tang\hdmi_audio_packetizer.sv',
        'rtl\tang\audio_sampler_48k.sv', 'rtl\tang\audio_tone.v',
        'rtl\retrocade\top_retrocade_sega8.sv', 'rtl\retrocade\sega8_video.sv', 'rtl\retrocade\sega8_testpat.v',
        'rtl\retrocade\sega8_sdram16.v', 'rtl\retrocade\sega8_companion.v', 'rtl\retrocade\sega8_sysctrl.v',
        'rtl\retrocade\sega8_osd.v', 'rtl\retrocade\sega8_loader.v',
        'rtl\retrocade\companion\mcu_spi.v', 'rtl\retrocade\companion\hid.v', 'rtl\retrocade\companion\sd_card.v',
        'rtl\retrocade\companion\sd_rw.v', 'rtl\retrocade\companion\sdcmd_ctrl.v',
        'sim\sdram_model_sega8.v', 'sim\tb_sega8_retro.sv')
    & $iv -g2012 -s tb_sega8_retro -o "$dir\retro.vvp" -f $machine @rtl
    if ($LASTEXITCODE) { throw 'Elaborating the system test failed.' }
    & $vvp "$dir\retro.vvp"
    if ($LASTEXITCODE) { throw 'Sega 8-bit Retrocade system test failed.' }
} finally { Pop-Location }
