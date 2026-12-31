//
// Game Gear + Master System ("Sega 8-bit") for the Papilio Retrocade
// (Tang Primer 20K module, GW2A-LV18PG256C8/I7, ESP32-S3 FPGA-Companion).
//
// Console: sega8_machine (nand2mario's smstang T80 / SMS-GG VDP / JT89 PSG plus the mapper block
// and 93C46 EEPROM of dsayphen/PCEGT_TangNano), unchanged.
// Derived from rtl/top_tang_nano20k_sega8.sv (the Nano 20K profile) and the Retrocade layer of
// the PC Engine port (rtl/retrocade/top_retrocade.v).
//
//   * the cartridge comes from the microSD card through FPGA-Companion: sega8_loader streams the
//     mounted file into the external 16-bit SDRAM, skips a 512 byte copier header, mirrors small
//     images, and detects Codemasters boards (MAME's header rule). The file selector that was
//     used says Game Gear (index 0) or Master System (index 1).
//   * the menu "Board" entry overrides the detected board (sega8_machine.mapper[4:0], bit 7 =
//     Game Gear cartridge in Master System mode).
//   * test picture (colour bars) on HDMI until a cartridge runs.
//   * Game Gear "LCD 3x": the 160x144 LCD window at 480x432 in the middle of the 640x480 picture.
//
// Removed against the Nano 20K top: PicoRV32 iosys and firmware, dual_gamepad, hucard_park, the
// reconfig IOBUF, I2S amplifier, UART, LEDs and buttons, the 32-bit SDRAM controller.
// Only ports that are wired on the Retrocade are declared.
//
module top_retrocade_sega8 #(
    parameter SDRAM_CHIP_CLK_0DEG = 0,   // 0: SDRAM chip clock = master clock inverted (180 deg), 1: not inverted
    parameter FORCE_PATTERN = 0          // 1: always show the test picture (bring-up)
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

localparam FREQ = 26_870_192;

// ===========================================================================
// Clocks and reset
// ===========================================================================
wire mclk, clk_pixel, clk_serial, locked, video_locked;
sega8_pll clocks (
    .clkin(sys_clk), .mclk(), .clk_sdram(), .clk_z80(mclk),
    .clk_pixel(clk_pixel), .clk_serial(clk_serial),
    .locked(locked), .video_locked(video_locked)
);
wire clk_sdram = SDRAM_CHIP_CLK_0DEG ? mclk : ~mclk;
assign O_sdram_clk = clk_sdram;

reg [15:0] reset_count = '1;
reg        resetn = 1'b0;
always @(posedge mclk) begin
    if (!locked) begin
        reset_count <= '1;
        resetn <= 1'b0;
    end else if (reset_count != 0) reset_count <= reset_count - 1'b1;
    else resetn <= 1'b1;
end

reg [2:0] pix_reset = 0;
always @(posedge clk_pixel) pix_reset <= {pix_reset[1:0], video_locked && resetn};
wire pix_resetn = pix_reset[2];

// ===========================================================================
// FPGA Companion: menu, SD card, pads, OSD and the cartridge loader
// ===========================================================================
wire        ld_wr, ld_busy, ld_idle, loading, image_valid;
wire [22:0] ld_addr;
wire [7:0]  ld_data;
wire        game_gear, codemasters, new_media;
wire [21:0] rom_mask, rom_last;

wire        game_reset;
wire [4:0]  cfg_board;
wire        cfg_gg_zoom;
wire [1:0]  cfg_scanline;
wire [3:0]  cfg_volume;
wire [11:0] joy1, joy2;

wire [10:0] osd_x;
wire [9:0]  osd_y;
wire        osd_de, osd_enabled, osd_enable, osd_pix;

sega8_companion u_companion (
    .clk(mclk), .resetn(resetn),
    .sd_clk(sdclk), .sd_cmd(sdcmd), .sd_dat(sddat),
    .mcu_din(mcu_din), .mcu_dout(mcu_dout), .mcu_clk(mcu_clk), .mcu_ss(mcu_ss), .mcu_intn(mcu_intn),
    .osd_clk(clk_pixel), .osd_x(osd_x), .osd_y(osd_y), .osd_de(osd_de),
    .osd_enabled(osd_enabled), .osd_enable(osd_enable), .osd_pix(osd_pix),
    .joy1_btns(joy1), .joy2_btns(joy2),
    .system_reset(game_reset), .cfg_board(cfg_board), .cfg_gg_zoom(cfg_gg_zoom),
    .cfg_scanline(cfg_scanline), .cfg_volume(cfg_volume),
    .ld_wr(ld_wr), .ld_addr(ld_addr), .ld_data(ld_data), .ld_busy(ld_busy), .ld_idle(ld_idle),
    .loading(loading), .image_valid(image_valid), .game_gear(game_gear),
    .codemasters(codemasters), .new_media(new_media), .rom_mask(rom_mask), .rom_last(rom_last)
);

// Pads. Companion delivers an Xbox BLE pad with the button order fixed to 0 (as for the NES port):
// joy[8] = A, joy[0] = B and left stick click, joy[1] = X, joy[9] = right stick click,
// joy[3] = Start (not sent by an Xbox pad: Menu opens the OSD), joy[4..7] = up/down/left/right.
// Button 1 = A, Button 2 = B or X, Start (GG Start / SMS Pause) = joy[3] or the right stick click.
// Both pads drive the one console port.
function [6:0] to_pad(input [11:0] j);
    to_pad = {j[3] | j[9], j[0] | j[1], j[8], j[7], j[6], j[5], j[4]};   // Start, B2, B1, Right, Left, Down, Up
endfunction
wire [6:0] pad_all = to_pad(joy1) | to_pad(joy2);
// sega8_machine pad bits: 0 Up, 1 Down, 2 Left, 3 Right, 4 Button 1, 5 Button 2, 6 Start
wire [6:0] game_pad = {pad_all[6], pad_all[5], pad_all[4], pad_all[3], pad_all[2], pad_all[1], pad_all[0]};

// ===========================================================================
// SDRAM (16 bit) and the cartridge mirror / hole logic
// ===========================================================================
wire        sdram_init_done;
wire        running;
wire [21:0] cart_addr;
wire        cart_rd, rom_rdy;
wire [7:0]  rom_do;

// Missing cartridge address pins mirror small ROMs. Holes in a non-power-of-two cartridge must
// not expose the previous game's data.
wire [21:0] rom_a = cart_addr & rom_mask;
wire        hole  = rom_a > rom_last;

sega8_sdram16 #(.REFRESH_INTERVAL(192), .CHIP_CLK_0DEG(SDRAM_CHIP_CLK_0DEG)) ram (
    .clk(mclk), .resetn(resetn),
    .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_cas_n(O_sdram_cas_n),
    .O_sdram_wen_n(O_sdram_wen_n), .IO_sdram_dq(IO_sdram_dq), .O_sdram_addr(O_sdram_addr),
    .O_sdram_ba(O_sdram_ba), .O_sdram_dqm(O_sdram_dqm),
    .ld_wr(ld_wr), .ld_addr(ld_addr), .ld_data(ld_data), .ld_busy(ld_busy), .ld_idle(ld_idle),
    .ld_active(loading),
    .rom_rd(running && cart_rd && !hole), .rom_a(rom_a), .rom_do(rom_do), .rom_rdy(rom_rdy),
    .init_done(sdram_init_done)
);

// ===========================================================================
// Board selection and console reset
// ===========================================================================
// Menu "Board" entry (see sega8.xml; Companion sends the entry number) -> sega8_machine.mapper
// (bits 4:0 board, bit 7 Game Gear cartridge in Master System mode).
function [7:0] board_code(input [4:0] entry, input cm);
    case (entry)
        0:  board_code = cm ? 8'd2 : 8'd0;     // Auto: Codemasters if the header rule matched, else Sega
        1:  board_code = 8'd0;                 // Sega
        2:  board_code = 8'd2;                 // Codemasters
        3:  board_code = 8'd3;                 // Korean
        4:  board_code = 8'd5;                 // Korean MSX 8K
        5:  board_code = 8'd23;                // EEPROM (93C46)
        6:  board_code = 8'h80;                // Sega board, Game Gear cartridge in Master System mode
        7:  board_code = 8'd1;                 // None (up to 48 KiB)
        8:  board_code = 8'd4;                 // Korean v2
        9:  board_code = 8'h84;                // Korean v2, SMS-mode GG
        10: board_code = 8'd6;                 // Korean Nemesis
        11: board_code = 8'd7;                 // Janggun
        12: board_code = 8'd8;                 // 4 PAK All Action
        13: board_code = 8'd9;                 // Hi-Com
        14: board_code = 8'd10;                // Multi 32K
        15: board_code = 8'd11;                // Korean 188 in 1
        16: board_code = 8'd12;                // Seo Jin
        17: board_code = 8'd13;                // Multi 16K/32K v1
        18: board_code = 8'd14;                // Multi 16K/32K v2
        19: board_code = 8'd15;                // Multi 2x16K v1
        20: board_code = 8'd16;                // Multi 2x16K v2
        21: board_code = 8'd17;                // Multi 32K/16K
        22: board_code = 8'd18;                // Multi 8K
        23: board_code = 8'd19;                // Zemina 4x8K
        24: board_code = 8'd20;                // Zemina 16K/32K
        25: board_code = 8'd21;                // Hwasung
        26: board_code = 8'd22;                // Korean MSX 16K
        default: board_code = cm ? 8'd2 : 8'd0;
    endcase
endfunction

assign running = resetn && sdram_init_done && image_valid && !loading;
wire ram_clearing;                       // a new cartridge is wiping the cartridge RAM
wire console_reset = !running || game_reset || ram_clearing;

// The board and the console type are latched while the console is in reset
// (press Reset in the menu after changing Board).
wire [7:0] board_now = board_code(cfg_board, codemasters);
reg [7:0] mapper_l;
reg       gg_l;
always @(posedge mclk)
    if (console_reset) begin
        mapper_l <= board_now;
        gg_l     <= game_gear && !board_now[7];
    end

// media_change: high for a newly loaded cartridge until the console has run for a while
reg       media_pend = 1'b0;
reg [5:0] run_cnt = 0;
always @(posedge mclk) begin
    if (console_reset) run_cnt <= 0;
    else if (!run_cnt[5]) run_cnt <= run_cnt + 1'b1;
    if (new_media) media_pend <= 1'b1;
    else if (run_cnt[5]) media_pend <= 1'b0;
end

// ===========================================================================
// The console
// ===========================================================================
wire        ce_pix, hblank, vblank, mode224, mode240;
wire [8:0]  mx, my;
wire [23:0] rgb;
wire signed [15:0] audio_left, audio_right;

sega8_machine machine (
    .clk(mclk), .reset(console_reset), .gg(gg_l), .pause(1'b0),
    .mapper(mapper_l[4:0]), .media_change(media_pend), .ram_clearing(ram_clearing),
    .pad(osd_enabled ? 7'd0 : game_pad),
    .rom_addr(cart_addr), .rom_rd(cart_rd),
    .rom_data(hole ? 8'hff : rom_do), .rom_ready(hole || rom_rdy),
    .pixel_ce(ce_pix), .x(mx), .y(my), .rgb(rgb),
    .hsync(), .vsync(), .hblank(hblank), .vblank(vblank), .mode224(mode224), .mode240(mode240),
    .audio_l(audio_left), .audio_r(audio_right)
);

// ===========================================================================
// Video: machine or test picture -> line buffer scaler -> HDMI
// ===========================================================================
wire        tp_ce, tp_hblank, tp_vblank;
wire [8:0]  tp_x, tp_y;
wire [11:0] tp_rgb;
sega8_testpat testpat (
    .clk(mclk), .resetn(resetn), .pixel_ce(tp_ce), .x(tp_x), .y(tp_y), .rgb(tp_rgb),
    .hblank(tp_hblank), .vblank(tp_vblank)
);

wire        use_pat = (FORCE_PATTERN != 0) || !running;
wire        v_ce     = use_pat ? tp_ce : ce_pix;
wire        v_hblank = use_pat ? tp_hblank : hblank;
wire        v_vblank = use_pat ? tp_vblank : vblank;
wire [8:0]  v_x      = use_pat ? tp_x : mx;
wire [8:0]  v_y      = use_pat ? tp_y : my;
wire [11:0] v_rgb    = use_pat ? tp_rgb : {rgb[23:20], rgb[15:12], rgb[7:4]};

// Game Gear LCD 3x: only for a real Game Gear picture (not SMS-mode cartridges, not the test picture)
wire        gg3x = gg_l && !cfg_gg_zoom && !use_pat;
wire [8:0]  lcd_top = mode224 ? 9'd40 : mode240 ? 9'd48 : 9'd24;

reg [2:0] osd_en_d = 0, osd_pix_d = 0;
always @(posedge clk_pixel) begin
    osd_en_d  <= {osd_en_d[1:0],  osd_enable};
    osd_pix_d <= {osd_pix_d[1:0], osd_pix};
end
// the scaler's overlay mux is 3 clocks behind the coordinates; osd_pix is a clock late already
wire osd_on   = osd_en_d[2];
wire osd_text = osd_pix_d[1];
wire [23:0] osd_rgb = osd_text ? 24'hffffff : 24'h200060;

// output line of the first console line: 48 for 192 lines, 16 for 224, 0 for 240; the Game Gear 3x view
// starts the console 26 lines above the frame (see sega8_video.sv)
wire [9:0] top_line = gg3x ? 10'd498 : (use_pat || (!mode224 && !mode240)) ? 10'd48 :
                      mode224 ? 10'd16 : 10'd0;

wire [23:0] out_rgb;
wire        hs, vs, de;
wire [10:0] pixel_x;
wire [9:0]  pixel_y, frame_height;
sega8_video scaler (
    .clk(mclk), .resetn(resetn), .ce(v_ce), .hblank(v_hblank), .vblank(v_vblank), .rgb(v_rgb),
    .active_top(top_line),
    .pal(1'b0), .gg3x(gg3x), .src_x(v_x), .src_y(v_y), .lcd_top(lcd_top),
    .clk_pixel(clk_pixel), .pixel_resetn(pix_resetn), .zoom(2'd1), .scanline(cfg_scanline),
    .overlay(osd_on), .overlay_rgb(osd_rgb),
    .osd_x(osd_x), .osd_y(osd_y), .osd_de(osd_de),
    .out_rgb(out_rgb), .hs(hs), .vs(vs), .de(de),
    .pixel_x(pixel_x), .pixel_y(pixel_y), .frame_height(frame_height)
);

// ===========================================================================
// Audio: volume -> 48 kHz sampler -> HDMI audio
// ===========================================================================
wire signed [19:0] gained_l, gained_r;
audio_tone #(.TONE_ENABLE(0)) volume (
    .clk(mclk), .resetn(resetn), .volume(cfg_volume), .bass(4'd5), .treble(4'd5),
    .in_l({audio_left, 4'b0}), .in_r({audio_right, 4'b0}), .out_l(gained_l), .out_r(gained_r)
);
wire signed [15:0] left  = running && !osd_enabled ? gained_l[19:4] : 16'sd0;
wire signed [15:0] right = running && !osd_enabled ? gained_r[19:4] : 16'sd0;

wire clk_audio;
wire signed [15:0] hdmi_left, hdmi_right;
audio_sampler_48k #(.CLOCK_HZ(FREQ)) sampler (
    .clk_sys(mclk), .resetn(resetn), .audio_left({left, 4'd0}), .audio_right({right, 4'd0}),
    .clk_audio(clk_audio), .sample_left(hdmi_left), .sample_right(hdmi_right)
);

dvi_tx #(.HDMI_AUDIO(1), .SERIAL_RESET_SYNC(1), .H_TOTAL(988), .ACTIVE_X(0), .ACTIVE_Y(0),
         .AUDIO_SAMPLES_PER_PACKET(1), .PREAMBLE_NEXT_LINE(1), .AUDIO_ACR_COUNTER_BITS(15)) video (
    .clk_pix(clk_pixel), .clk_pix5(clk_serial), .resetn(pix_resetn),
    .r(out_rgb[23:16]), .g(out_rgb[15:8]), .b(out_rgb[7:0]), .de(de), .hsync(hs), .vsync(vs),
    .pix_x(pixel_x), .pix_y(pixel_y), .frame_height(frame_height),
    .audio_enable(1'b1), .clk_audio(clk_audio), .audio_left(hdmi_left), .audio_right(hdmi_right),
    .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n)
);

endmodule
