//
// PC Engine / TurboGrafx-16 / SuperGrafx for the Papilio Retrocade
// (Tang Primer 20K module, GW2A-LV18PG256C8/I7, ESP32-S3 FPGA-Companion).
//
// Derived from rtl/top_tang_nano20k.v of PCEGT_TangNano (SuperGrafx profile).
//   * ROM images come from the microSD card through FPGA-Companion: pce_loader
//     writes the mounted .pce / .sgx file into the external 16-bit SDRAM.
//   * both VDC VRAMs in SDRAM; work RAM, palette, sprite buffers and the
//     backup RAM in BSRAM (inside pce_core)
//   * genlocked line doubler -> DVI/HDMI with audio, OSD overlay from Companion
//   * one pad from the Companion (USB pads), 2 / 6 button and SF2 modes
//
// Removed against the Nano 20K top: PicoRV32 iosys and firmware, UART loader,
// the SNES/GT pad readers, the physical HuCard reader, I2S amplifier, reconfig
// pin, LEDs, buttons, UART diagnostics, cheats, CD-ROM^2.
//
// Only ports that are wired on the Retrocade are declared.
//

module top_retrocade #(
    parameter SDRAM_PHASE = "1000"      // SDRAM chip clock phase (sweepable)
) (
    input  wire        sys_clk,         // 27 MHz crystal

    // microSD socket (SD mode, 4 bit); the ESP32 reads it through the FPGA
    output wire        sdclk,
    inout  wire        sdcmd,
    inout  wire [3:0]  sddat,

    // FPGA Companion on the ESP32-S3
    input  wire        mcu_clk,
    input  wire        mcu_ss,
    output wire        mcu_dout,
    input  wire        mcu_din,
    output wire        mcu_intn,

    // external 16 bit SDRAM (W9825G6KH). CKE is not wired on this board.
    output wire        O_sdram_clk,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    inout  wire [15:0] IO_sdram_dq,
    output wire [12:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    output wire [1:0]  O_sdram_dqm,

    // HDMI
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n
);

localparam CLK_SYS_HZ = 43_200_000;

// ===========================================================================
// Clocks
// ===========================================================================
wire clk_sys;        // 43.2 MHz
wire clk_mem;        // 86.4 MHz SDRAM controller
wire clk_sdram;      // 86.4 MHz, SDRAM_PHASE shifted: the chip clock
wire clk_pix5;       // 129.6 MHz
wire clk_pix;        // 25.92 MHz
wire lock_main;
wire lock_hdmi;

pll_main #(.SDRAM_PHASE(SDRAM_PHASE)) u_pll_main (
    .clkin   (sys_clk),
    .clkout  (clk_mem),
    .clkoutp (clk_sdram),
    .clkoutd (clk_sys),
    .lock    (lock_main)
);

pll_hdmi u_pll_hdmi (
    .clkin  (sys_clk),
    .clkout (clk_pix5),
    .lock   (lock_hdmi)
);

clkdiv5 u_clkdiv (
    .hclkin (clk_pix5),
    .resetn (lock_hdmi),
    .clkout (clk_pix)
);

// ===========================================================================
// Resets
// ===========================================================================
// system reset, released a while after both PLLs have locked
reg [7:0] pwr_cnt = 8'd0;
reg       sys_resetn = 1'b0;

always @(posedge clk_sys) begin
    if (!(lock_main && lock_hdmi)) begin
        pwr_cnt    <= 8'd0;
        sys_resetn <= 1'b0;
    end else if (pwr_cnt != 8'hFF) begin
        pwr_cnt <= pwr_cnt + 8'd1;
    end else begin
        sys_resetn <= 1'b1;
    end
end

// pixel domain reset
reg [2:0] pix_rst_sync = 3'b000;
always @(posedge clk_pix)
    pix_rst_sync <= {pix_rst_sync[1:0], lock_hdmi};
wire pix_resetn = pix_rst_sync[2];

// ===========================================================================
// FPGA Companion: menu, SD card, pad, OSD and the ROM loader
// ===========================================================================
wire        ld_wr;
wire [22:0] ld_addr;
wire [7:0]  ld_data;
wire        ld_busy;
wire        ld_idle;
wire        loading;
wire        image_valid;
wire [7:0]  rom_sz;
wire [22:0] rom_offset;
wire        sgx_mode;

wire        game_reset;         // "Reset" in the menu
wire [1:0]  cfg_pad;
wire        cfg_sprites32;
wire [1:0]  cfg_scanline;
wire [1:0]  cfg_zoom;
wire [3:0]  cfg_volume;
wire [11:0] pad_btn;

wire [10:0] osd_x;
wire [9:0]  osd_y;
wire        osd_de;
wire        osd_enable;
wire        osd_pix;

pce_companion u_companion (
    .clk          (clk_sys),
    .resetn       (sys_resetn),

    .sd_clk       (sdclk),
    .sd_cmd       (sdcmd),
    .sd_dat       (sddat),

    .mcu_din      (mcu_din),
    .mcu_dout     (mcu_dout),
    .mcu_clk      (mcu_clk),
    .mcu_ss       (mcu_ss),
    .mcu_intn     (mcu_intn),

    .osd_clk      (clk_pix),
    .osd_x        (osd_x),
    .osd_y        (osd_y),
    .osd_de       (osd_de),
    .osd_enable   (osd_enable),
    .osd_pix      (osd_pix),

    .joy1_btns    (pad_btn),

    .system_reset (game_reset),
    .cfg_pad      (cfg_pad),
    .cfg_sprites32(cfg_sprites32),
    .cfg_scanline (cfg_scanline),
    .cfg_zoom     (cfg_zoom),
    .cfg_volume   (cfg_volume),

    .ld_wr        (ld_wr),
    .ld_addr      (ld_addr),
    .ld_data      (ld_data),
    .ld_busy      (ld_busy),
    .ld_idle      (ld_idle),
    .loading      (loading),
    .image_valid  (image_valid),
    .rom_sz       (rom_sz),
    .rom_offset   (rom_offset),
    .sgx_mode     (sgx_mode)
);

// ===========================================================================
// SDRAM (16 bit)
// ===========================================================================
wire        rom_rd;
wire [21:0] rom_a;
wire [7:0]  rom_do;
wire        rom_rdy;
wire [15:0] vram0_a;
wire [15:0] vram0_do;
wire [15:0] vram0_di;
wire        vram0_rd;
wire        vram0_we;
wire [15:0] vram1_a;
wire [15:0] vram1_do;
wire [15:0] vram1_di;
wire        vram1_rd;
wire        vram1_we;
wire        vid_ce;
wire        vram_refresh_window;
wire        sdram_init_done;

pce_sdram_ctrl_16 #(
    .FREQ      (86_400_000),
    .VDC1_BANK (2'd1)
) u_mem (
    .clk           (clk_sys),
    .clk_mem       (clk_mem),
    .clk_sdram     (clk_sdram),
    .clkref        (vid_ce),
    .refresh_window(vram_refresh_window),
    .resetn        (sys_resetn),

    .O_sdram_clk   (O_sdram_clk),
    .O_sdram_cs_n  (O_sdram_cs_n),
    .O_sdram_cas_n (O_sdram_cas_n),
    .O_sdram_ras_n (O_sdram_ras_n),
    .O_sdram_wen_n (O_sdram_wen_n),
    .IO_sdram_dq   (IO_sdram_dq),
    .O_sdram_addr  (O_sdram_addr),
    .O_sdram_ba    (O_sdram_ba),
    .O_sdram_dqm   (O_sdram_dqm),

    .ld_wr         (ld_wr),
    .ld_addr       (ld_addr),
    .ld_data       (ld_data),
    .ld_busy       (ld_busy),
    .ld_idle       (ld_idle),
    .ld_active     (loading),

    .rom_rd        (rom_rd),
    .rom_a         (rom_a),
    .rom_offset    (rom_offset),
    .rom_do        (rom_do),
    .rom_rdy       (rom_rdy),

    .vram_addr     (vram0_a),
    .vram_din      (vram0_do),
    .vram_dout     (vram0_di),
    .vram_rd       (vram0_rd),
    .vram_we       (vram0_we),

    .vram1_addr    (vram1_a),
    .vram1_din     (vram1_do),
    .vram1_dout    (vram1_di),
    .vram1_rd      (vram1_rd),
    .vram1_we      (vram1_we),

    .init_done     (sdram_init_done)
);

// ===========================================================================
// Core reset
//
// The console is held in reset while the SDRAM is initialising, while a ROM
// image is being copied from the card, when no image has been loaded yet and
// for 64k clocks (1.5 ms) afterwards, which is long enough for the COLD_RESET
// memory clear inside the core to complete. `loading` is high for the whole of
// any transfer, until the last byte has really reached the memory array.
// ===========================================================================
wire rst_trigger = !sdram_init_done || loading || !image_valid || game_reset;

localparam RST_EXTRA_CYCLES = 17'd65535;
localparam RST_TOTAL_CYCLES = 17'd65536 + RST_EXTRA_CYCLES;

reg [16:0] rst_cnt = 17'd0;
always @(posedge clk_sys) begin
    if (!sys_resetn || rst_trigger)
        rst_cnt <= 17'd0;
    else if (rst_cnt < RST_TOTAL_CYCLES)
        rst_cnt <= rst_cnt + 17'd1;
end

wire core_reset = ~rst_cnt[16];
// refresh may ignore the VDCs only while the core (and so both VDCs) is held in reset
assign vram_refresh_window = core_reset;

// ===========================================================================
// The console (SuperGrafx build: second VDC and VPC, no CD, no cheats)
// ===========================================================================
wire [1:0]  joy_out;
wire [3:0]  joy_in;
wire [19:0] aud_l_raw;
wire [19:0] aud_r_raw;
wire [19:0] aud_l;
wire [19:0] aud_r;
wire        clk_audio_48k;
wire signed [15:0] audio_left_48k;
wire signed [15:0] audio_right_48k;
wire [2:0]  vid_r, vid_g, vid_b;
wire        vid_hs, vid_vs, vid_hbl, vid_vbl;
wire [1:0]  vid_dcc;
wire [6:0]  vid_hdw_dbg;
wire [6:0]  vid_hds_dbg;
wire [4:0]  vid_hsw_dbg;
wire [6:0]  vid_hde_dbg;
wire [4:0]  vid_vsw_dbg;
wire [7:0]  vid_vds_dbg;
wire [8:0]  vid_vdw_dbg;
wire [7:0]  vid_vcr_dbg;
wire [7:0]  vid_vce_cr_dbg;
wire [15:0] vid_vce_wr_dbg;

pce_core #(
    .SGX_SUPPORT (1),
    .CD_SUPPORT  (0),
    .AC_SUPPORT  (0),
    .CHEAT_SUPPORT (0),
    .CHEAT_MAX_CODES (1),
    .VDC1_SUPPORT (1),
    .INTERNAL_VRAM (0)
) u_pce (
    .clk        (clk_sys),
    .reset      (core_reset),
    .cold_reset (core_reset),
    .cpu_pause  (1'b0),
    .cheat_apply (1'b0),
    .cheat_reset (1'b0),
    .cheat_code  (129'd0),

    .rom_rd     (rom_rd),
    .rom_rdy    (rom_rdy),
    .rom_a      (rom_a),
    .rom_do     (rom_do),
    .rom_sz     (rom_sz),
    .sgx_mode   (sgx_mode),
    .cd_enable  (1'b0),
    .cd_audio_hold (1'b0),
    .cd_audio_enabled (1'b0),
    .adpcm_audio_enabled (1'b0),
    .sprites_double (cfg_sprites32),
    .rom_pop    (1'b0),
    .brm_host_addr (11'd0),
    .brm_host_data (8'd0),
    .brm_host_we   (1'b0),
    .brm_host_access (1'b0),
    .brm_host_q    (),

    .vram0_a    (vram0_a),
    .vram0_do   (vram0_do),
    .vram0_di   (vram0_di),
    .vram0_rd   (vram0_rd),
    .vram0_we   (vram0_we),

    .vram1_a    (vram1_a),
    .vram1_do   (vram1_do),
    .vram1_di   (vram1_di),
    .vram1_rd   (vram1_rd),
    .vram1_we   (vram1_we),

    .joy_out    (joy_out),
    .joy_in     (joy_in),

    .aud_l      (aud_l_raw),
    .aud_r      (aud_r_raw),

    .vid_ce     (vid_ce),
    .vid_r      (vid_r),
    .vid_g      (vid_g),
    .vid_b      (vid_b),
    .vid_hs     (vid_hs),
    .vid_vs     (vid_vs),
    .vid_hbl    (vid_hbl),
    .vid_vbl    (vid_vbl),
    .vid_dcc    (vid_dcc),
    .vid_hdw_dbg (vid_hdw_dbg),
    .vid_hds_dbg (vid_hds_dbg),
    .vid_hsw_dbg (vid_hsw_dbg),
    .vid_hde_dbg (vid_hde_dbg),
    .vid_vsw_dbg (vid_vsw_dbg),
    .vid_vds_dbg (vid_vds_dbg),
    .vid_vdw_dbg (vid_vdw_dbg),
    .vid_vcr_dbg (vid_vcr_dbg),
    .vid_vce_cr_dbg (vid_vce_cr_dbg),
    .vid_vce_wr_dbg (vid_vce_wr_dbg)
    ,.cd_stat       (16'd0)
    ,.cd_stat_get   (1'b0)
    ,.cd_comm       ()
    ,.cd_comm_send  ()
    ,.cd_dout_req   (1'b0)
    ,.cd_dout       ()
    ,.cd_dout_send  ()
    ,.cd_reset      ()
    ,.cd_data       (8'd0)
    ,.cd_wr         (1'b0)
    ,.cd_data_end   ()
    ,.cd_dm         (1'b0)
    ,.cd_fifo_halffull ()
    ,.cd_phase_dbg  ()
    ,.cdda_usedw_dbg ()
    ,.adpcm_dbg ()
    ,.adram_a ()
    ,.adram_di ()
    ,.adram_do (4'd0)
    ,.adram_we ()
    ,.adram_rd ()
    ,.adram_clken ()
    ,.ext_ram_a   ()
    ,.ext_ram_do  ()
    ,.ext_ram_di  (8'd0)
    ,.ext_ram_ce  ()
    ,.ext_ram_rd  ()
    ,.ext_ram_wr  ()
    ,.ext_ram_rdy (1'b1)
);

// ===========================================================================
// Game pad (from the Companion, SNES bit order)
//   0:B 1:Y 2:Select 3:Start 4:Up 5:Down 6:Left 7:Right 8:A 9:X 10:L 11:R
// cfg_pad: 0 = 2 button, 1 = 6 button, 2 = Street Fighter II layout
// ===========================================================================
wire pad_mode     = |cfg_pad;
wire pad_mode_sf2 = cfg_pad[1];

pce_pad u_joy (
    .clk      (clk_sys),
    .joy_out  (joy_out),
    .joy_in   (joy_in),
    .pad_mode (pad_mode),
    .up       (pad_btn[4]),
    .down     (pad_btn[5]),
    .left     (pad_btn[6]),
    .right    (pad_btn[7]),
    .btn_i    (pad_mode_sf2 ? pad_btn[11] : pad_btn[8]), // SF2 R -> PCE I
    .btn_ii   (pad_mode_sf2 ? pad_btn[8]  : pad_btn[0]), // SF2 A -> PCE II
    .btn_iii  (pad_mode_sf2 ? pad_btn[0]  : pad_btn[9]), // SF2 B -> PCE III
    .btn_iv   (pad_btn[1]),                              // SF2 Y -> PCE IV
    .btn_v    (pad_mode_sf2 ? pad_btn[9]  : pad_btn[10]), // SF2 X -> PCE V
    .btn_vi   (pad_mode_sf2 ? pad_btn[10] : pad_btn[11]), // SF2 L -> PCE VI
    .sel      (pad_btn[2]),                              // Select
    .run      (pad_btn[3])                               // Start -> Run
);

// ===========================================================================
// Video: genlocked line doubler + OSD overlay + HDMI
// ===========================================================================
wire [7:0] vga_r_raw, vga_g_raw, vga_b_raw;
wire       vga_hs_raw, vga_vs_raw, vga_de_raw;
wire [7:0] vga_r, vga_g, vga_b;
wire       vga_hs, vga_vs, vga_de;
wire [10:0] vga_x;
wire [9:0]  vga_y;
wire [9:0]  vid_px_dbg;

video_scandoubler u_scandoubler (
    .clk_sys    (clk_sys),
    .ce_pix     (vid_ce),
    .r_in       (vid_r),
    .g_in       (vid_g),
    .b_in       (vid_b),
    .hs_in      (vid_hs),
    .vs_in      (vid_vs),
    .hbl_in     (vid_hbl),
    .dcc_in     (vid_dcc),
    .hdw_in     (vid_hdw_dbg),
    .hds_in     (vid_hds_dbg),
    .zoom_in    (cfg_zoom),
    .scan_in    (cfg_scanline),
    .px_per_line_dbg (vid_px_dbg),

    .clk_pix    (clk_pix),
    .pix_resetn (pix_resetn),
    .vga_r      (vga_r_raw),
    .vga_g      (vga_g_raw),
    .vga_b      (vga_b_raw),
    .vga_hs     (vga_hs_raw),
    .vga_vs     (vga_vs_raw),
    .vga_de     (vga_de_raw),
    .vga_x      (vga_x),
    .vga_y      (vga_y),
    .osd_x      (osd_x),
    .osd_y      (osd_y),
    .osd_de     (osd_de)
);

// colour matrix, plain colour (mix = 0)
color_mix u_color_mix (
    .clk_vid    (clk_pix),
    .ce_pix     (1'b1),
    .mix        (3'b000),
    .R_in       (vga_r_raw),
    .G_in       (vga_g_raw),
    .B_in       (vga_b_raw),
    .HSync_in   (vga_hs_raw),
    .VSync_in   (vga_vs_raw),
    .HBlank_in  (~vga_de_raw),
    .VBlank_in  (1'b0),
    .R_out      (vga_r),
    .G_out      (vga_g),
    .B_out      (vga_b),
    .HSync_out  (vga_hs),
    .VSync_out  (vga_vs),
    .HBlank_out (),
    .VBlank_out ()
);
assign vga_de = vga_de_raw;

// The OSD coordinates lead the picture by three pixels (video_scandoubler.v);
// delay the overlay to line up with vga_*.
reg [2:0] osd_en_d;
reg [2:0] osd_pix_d;
always @(posedge clk_pix) begin
    osd_en_d  <= {osd_en_d[1:0],  osd_enable};
    osd_pix_d <= {osd_pix_d[1:0], osd_pix};
end
wire osd_on   = osd_en_d[2];
wire osd_text = osd_pix_d[2];

// Keep the picture visible beneath the OSD at 50% opacity, but render the
// glyphs fully opaque (white). The background is a dark red, as u8g2 menus expect.
wire [7:0] out_r = osd_on ? (osd_text ? 8'hff : ({1'b0, 8'h78} + {1'b0, vga_r}) >> 1) : vga_r;
wire [7:0] out_g = osd_on ? (osd_text ? 8'hff : ({1'b0, 8'h00} + {1'b0, vga_g}) >> 1) : vga_g;
wire [7:0] out_b = osd_on ? (osd_text ? 8'hff : ({1'b0, 8'h00} + {1'b0, vga_b}) >> 1) : vga_b;

dvi_tx #(.HDMI_AUDIO(1)) u_dvi (
    .clk_pix    (clk_pix),
    .clk_pix5   (clk_pix5),
    .resetn     (pix_resetn),
    .r          (out_r),
    .g          (out_g),
    .b          (out_b),
    .de         (vga_de),
    .hsync      (vga_hs),
    .vsync      (vga_vs),
    .pix_x      (vga_x),
    .pix_y      (vga_y),
    .audio_enable (1'b1),
    .clk_audio  (clk_audio_48k),
    .audio_left (audio_left_48k),
    .audio_right (audio_right_48k),
    .tmds_clk_p (tmds_clk_p),
    .tmds_clk_n (tmds_clk_n),
    .tmds_d_p   (tmds_d_p),
    .tmds_d_n   (tmds_d_n)
);

// ===========================================================================
// Audio (HDMI only)
// ===========================================================================
audio_tone u_audio_tone (
    .clk     (clk_sys),
    .resetn  (sys_resetn),
    .volume  (cfg_volume),
    .bass    (4'd5),
    .treble  (4'd5),
    .in_l    (aud_l_raw),
    .in_r    (aud_r_raw),
    .out_l   (aud_l),
    .out_r   (aud_r)
);

audio_sampler_48k u_audio_sampler (
    .clk_sys     (clk_sys),
    .resetn      (sys_resetn),
    .audio_left  (aud_l),
    .audio_right (aud_r),
    .clk_audio   (clk_audio_48k),
    .sample_left (audio_left_48k),
    .sample_right(audio_right_48k)
);

endmodule
