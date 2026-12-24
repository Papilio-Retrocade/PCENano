//
// sega8_companion.v - FPGA-Companion link of the Sega 8-bit core (Game Gear / Master System)
// on the Papilio Retrocade. Derived from pce_companion.v of this repository.
//
// Same building blocks as MiSTle-Dev/snescore src/mistle/companion.v (Till Harbaum):
// mcu_spi, hid, sd_card, with PC Engine specific sysctrl, OSD and ROM loader.
//
module sega8_companion (
    input  wire        clk,            // 43.2 MHz console clock
    input  wire        resetn,

    // SD card
    output wire        sd_clk,
    inout  wire        sd_cmd,
    inout  wire [3:0]  sd_dat,

    // FPGA Companion (ESP32-S3) SPI
    input  wire        mcu_din,
    output wire        mcu_dout,
    input  wire        mcu_clk,
    input  wire        mcu_ss,
    output wire        mcu_intn,

    // OSD overlay (pixel clock domain)
    input  wire        osd_clk,
    input  wire [10:0] osd_x,
    input  wire [9:0]  osd_y,
    input  wire        osd_de,
    output wire        osd_enabled,
    output wire        osd_enable,
    output wire        osd_pix,

    // pads in SNES bit order: 0:B 1:Y 2:Select 3:Start 4:Up 5:Down 6:Left 7:Right
    //                         8:A 9:X 10:L 11:R
    output wire [11:0] joy1_btns,
    output wire [11:0] joy2_btns,

    // menu settings
    output wire        system_reset,
    output wire [4:0]  cfg_board,
    output wire        cfg_gg_zoom,
    output wire [1:0]  cfg_scanline,
    output wire [3:0]  cfg_volume,

    // ROM loader: SDRAM write port and image description
    output wire        ld_wr,
    output wire [22:0] ld_addr,
    output wire [7:0]  ld_data,
    input  wire        ld_busy,
    input  wire        ld_idle,
    output wire        loading,
    output wire        image_valid,
    output wire        game_gear,
    output wire        codemasters,
    output wire        new_media,
    output wire [21:0] rom_mask,
    output wire [21:0] rom_last
);

wire       system_buttons_order;

wire       mcu_data_strobe;
wire       mcu_data_start;
wire [7:0] mcu_data_out;

wire       mcu_sys_strobe;
wire       mcu_hid_strobe;
wire       mcu_osd_strobe;
wire       mcu_sdc_strobe;

wire [7:0] sys_data_out;
wire [7:0] hid_data_out;
wire [7:0] osd_data_out = 8'h55;  // OSD actually has no data output
wire [7:0] sdc_data_out;

mcu_spi mcu (
  .clk(clk),
  .reset(!resetn),

  .spi_io_ss (mcu_ss),
  .spi_io_clk(mcu_clk),
  .spi_io_din(mcu_din),
  .spi_io_dout(mcu_dout),

  .mcu_sys_strobe(mcu_sys_strobe),
  .mcu_hid_strobe(mcu_hid_strobe),
  .mcu_osd_strobe(mcu_osd_strobe),
  .mcu_sdc_strobe(mcu_sdc_strobe),
  .mcu_start(mcu_data_start),
  .mcu_dout(mcu_data_out),
  .mcu_sys_din(sys_data_out),
  .mcu_hid_din(hid_data_out),
  .mcu_osd_din(osd_data_out),
  .mcu_sdc_din(sdc_data_out)
);

wire [7:0] int_ack;
wire       sdc_iack = int_ack[3];
wire       sdc_int;

hid hid (
  .clk(clk),
  .reset(!resetn),

  .data_in_strobe(mcu_hid_strobe),
  .data_in_start(mcu_data_start),
  .data_in(mcu_data_out),
  .data_out(hid_data_out),

  .buttons_order(system_buttons_order),
  .joystick0(joy1_btns),
  .joystick1(joy2_btns)
);

sega8_sysctrl sysctrl (
  .clk(clk),
  .reset(!resetn),

  .data_in_strobe(mcu_sys_strobe),
  .data_in_start(mcu_data_start),
  .data_in(mcu_data_out),
  .data_out(sys_data_out),

  .int_out_n(mcu_intn),
  .int_in( { 4'b0000, sdc_int, 3'b000 }),
  .int_ack( int_ack ),

  .system_reset(system_reset),
  .system_buttons_order(system_buttons_order),
  .cfg_board(cfg_board),
  .cfg_gg_zoom(cfg_gg_zoom),
  .cfg_scanline(cfg_scanline),
  .cfg_volume(cfg_volume)
);

sega8_osd osd (
  .clk(clk),
  .reset(!resetn),

  .data_in_strobe(mcu_osd_strobe),
  .data_in_start(mcu_data_start),
  .data_in(mcu_data_out),

  .osd_clk(osd_clk),
  .osd_x(osd_x),
  .osd_y(osd_y),
  .osd_de(osd_de),
  .osd_enabled(osd_enabled),
  .osd_enable(osd_enable),
  .osd_pix(osd_pix)
);

// -------------------------- ROM loader --------------------------
wire [23:0] image_size;
wire [7:0]  image_target;
wire        image_mounted;

wire        sd_rd;
wire        sd_drive;
wire [31:0] sd_sector;
wire        sd_busy;
wire        sd_done;
wire        sd_outen;
wire [8:0]  sd_outaddr;
wire [7:0]  sd_outdata;

sega8_loader loader (
  .clk(clk),
  .resetn(resetn),

  .image_mounted(image_mounted),
  .image_size(image_size),
  .image_target(image_target),
  .sd_rd(sd_rd),
  .sd_drive(sd_drive),
  .sd_sector(sd_sector),
  .sd_busy(sd_busy),
  .sd_done(sd_done),
  .sd_outen(sd_outen),
  .sd_outaddr(sd_outaddr),
  .sd_outdata(sd_outdata),

  .ld_wr(ld_wr),
  .ld_addr(ld_addr),
  .ld_data(ld_data),
  .ld_busy(ld_busy),
  .ld_idle(ld_idle),

  .loading(loading),
  .image_valid(image_valid),
  .game_gear(game_gear),
  .codemasters(codemasters),
  .new_media(new_media),
  .rom_mask(rom_mask),
  .rom_last(rom_last)
);

sd_card #(
    .CLK_DIV(3'd1)
) sd_card (
    .rstn(resetn),
    .clk(clk),

    .sdclk(sd_clk),
    .sdcmd(sd_cmd),
    .sddat(sd_dat),

    .data_strobe(mcu_sdc_strobe),
    .data_start(mcu_data_start),
    .data_out(sdc_data_out),
    .data_in(mcu_data_out),

    .irq(sdc_int),
    .iack(sdc_iack),

    .image_mounted(image_mounted),
    .image_size(image_size),
    .image_target(image_target),

    .rstart(sd_rd),
    .rdrive(sd_drive),
    .wstart(1'b0),
    .rsector(sd_sector),
    .rbusy(sd_busy),
    .rdone(sd_done),

    .inbyte(8'd0),
    .outen(sd_outen),
    .outaddr(sd_outaddr),
    .outbyte(sd_outdata)
);

endmodule
