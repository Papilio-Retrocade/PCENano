//
// HDMI/DVI transmitter for the Tang Nano 20K.
//
// Three TMDS channels plus the TMDS clock, serialised with the Gowin OSER10
// primitives and driven off-chip through ELVDS_OBUF differential buffers.
// This is the same output structure the Sipeed Tang Nano 20K HDMI examples and
// NESTang use (GPLv3). Audio packets are inserted into horizontal blanking
// only when the user selects HDMI audio; otherwise this remains DVI-compatible.
//
// hsync / vsync are supplied as active-high pulses and are transmitted with
// negative polarity, which is what a 640x480 style mode expects.
//

module dvi_tx #(
    parameter HDMI_AUDIO = 1,
    parameter SERIAL_RESET_SYNC = 0,
    parameter SERIAL_RESET_NEG = 0,   // 1: the synchronised OSER10 reset is launched on the falling clk_pix5 edge (the
                                      //    OSER10 RESET recovery check is a half cycle from the rising edge)
    parameter H_TOTAL = 819,
    parameter ACTIVE_X = 152,
    parameter ACTIVE_Y = 42,
    parameter AUDIO_SAMPLES_PER_PACKET = 4,
    parameter PREAMBLE_NEXT_LINE = 0,
    parameter AUDIO_ACR_COUNTER_BITS = 20
) (
    input  wire       clk_pix,      // 25.92 MHz
    input  wire       clk_pix5,     // 129.6 MHz
    input  wire       resetn,

    input  wire [7:0] r,
    input  wire [7:0] g,
    input  wire [7:0] b,
    input  wire       de,
    input  wire       hsync,        // active high
    input  wire       vsync,        // active high
    input  wire [10:0] pix_x,
    input  wire [9:0]  pix_y,
    input  wire [9:0]  frame_height,
    input  wire        audio_enable,
    input  wire        clk_audio,
    input  wire signed [15:0] audio_left,
    input  wire signed [15:0] audio_right,

    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,
    output wire [2:0] tmds_d_n
);

wire [9:0] tmds_ch0;   // blue  + hsync/vsync
wire [9:0] tmds_ch1;   // green
wire [9:0] tmds_ch2;   // red

reg [1:0] audio_enable_sync;
always @(posedge clk_pix) begin
    if (!resetn)
        audio_enable_sync <= 2'b00;
    else
        audio_enable_sync <= {audio_enable_sync[0], audio_enable};
end
wire hdmi_audio_on = (HDMI_AUDIO != 0) && audio_enable_sync[1];

// Rebase the scaler's 819x524/526 timing so the 640x480 active window starts
// at (0,0), leaving its full horizontal blanking interval available for HDMI.
wire [10:0] cx = pix_x >= ACTIVE_X ? pix_x - ACTIVE_X : pix_x + (H_TOTAL - ACTIVE_X);
wire [9:0] cy = pix_y - ACTIVE_Y;

wire island_period = hdmi_audio_on && cx >= 11'd654 && cx < 11'd782;
wire island_preamble = hdmi_audio_on && cx >= 11'd644 && cx < 11'd652;
wire island_guard = hdmi_audio_on &&
                    ((cx >= 11'd652 && cx < 11'd654) ||
                     (cx >= 11'd782 && cx < 11'd784));
wire video_line = PREAMBLE_NEXT_LINE != 0 ?
                  (cy < 10'd479 || cy == frame_height - 1'b1) : cy < 10'd480;
wire video_preamble = hdmi_audio_on && video_line &&
                      cx >= H_TOTAL - 10 && cx < H_TOTAL - 2;
wire video_guard = hdmi_audio_on && video_line &&
                   cx >= H_TOTAL - 2 && cx < H_TOTAL;
wire packet_start = hdmi_audio_on && cx >= 11'd653 && cx < 11'd781 &&
                    cx[4:0] == 5'd13;
wire video_field_end = cx == 11'd639 && cy == 10'd479;

wire [2:0] mode = island_guard ? 3'd4 : island_period ? 3'd3 :
                  video_guard ? 3'd2 : de ? 3'd1 : 3'd0;
wire [1:0] c0 = {~vsync, ~hsync};
wire [1:0] c1 = {1'b0, video_preamble || island_preamble};
wire [1:0] c2 = {1'b0, island_preamble};
wire [8:0] packet_data;
wire [23:0] packet_header;
wire [55:0] packet_sub [3:0];
wire [11:0] island_data = {
    packet_data[8:5], packet_data[4:1],
    (cx != 0), packet_data[0], ~vsync, ~hsync
};

generate
    if (HDMI_AUDIO != 0) begin : g_hdmi_audio
        hdmi_audio_packetizer #(.SAMPLES_PER_PACKET(AUDIO_SAMPLES_PER_PACKET),
                               .ACR_COUNTER_BITS(AUDIO_ACR_COUNTER_BITS)) u_audio_packets (
            .clk_pixel       (clk_pix),
            .resetn          (resetn),
            .audio_enable    (hdmi_audio_on),
            .clk_audio       (clk_audio),
            .sample_left     (audio_left),
            .sample_right    (audio_right),
            .packet_start    (packet_start),
            .packet_period   (island_period),
            .video_field_end (video_field_end),
            .header          (packet_header),
            .sub             (packet_sub),
            .packet_data     (packet_data)
        );
    end else begin : g_no_hdmi_audio
        assign packet_data = 9'd0;
        assign packet_header = 24'd0;
        assign packet_sub[0] = 56'd0;
        assign packet_sub[1] = 56'd0;
        assign packet_sub[2] = 56'd0;
        assign packet_sub[3] = 56'd0;
    end
endgenerate

tmds_encoder enc0 (
    .clk(clk_pix), .resetn(resetn),
    .din(b), .ctrl(c0), .de(mode == 3'd1), .mode(mode),
    .data_island(island_data[3:0]), .dout(tmds_ch0)
);

tmds_encoder #(.CHANNEL(1)) enc1 (
    .clk(clk_pix), .resetn(resetn),
    .din(g), .ctrl(c1), .de(mode == 3'd1), .mode(mode),
    .data_island(island_data[7:4]), .dout(tmds_ch1)
);

tmds_encoder #(.CHANNEL(2)) enc2 (
    .clk(clk_pix), .resetn(resetn),
    .din(r), .ctrl(c2), .de(mode == 3'd1), .mode(mode),
    .data_island(island_data[11:8]), .dout(tmds_ch2)
);

wire [2:0] ser_reset;
generate
    if (SERIAL_RESET_SYNC != 0) begin : g_serial_reset
        // One synchroniser per OSER10 (kept apart) so each sits next to its serialiser: the RESET
        // recovery check of the OSER10 is only a half clk_pix5 cycle.
        (* syn_preserve = 1, syn_keep = 1 *) reg [2:0] reset_meta = 3'b111;
        (* syn_preserve = 1, syn_keep = 1 *) reg [2:0] reset_sync = 3'b111;
        if (SERIAL_RESET_NEG != 0) begin : g_neg
            always @(negedge clk_pix5 or negedge resetn)
                if (!resetn) begin
                    reset_meta <= 3'b111;
                    reset_sync <= 3'b111;
                end else begin
                    reset_meta <= 3'b000;
                    reset_sync <= reset_meta;
                end
        end else begin : g_pos
            always @(posedge clk_pix5 or negedge resetn)
                if (!resetn) begin
                    reset_meta <= 3'b111;
                    reset_sync <= 3'b111;
                end else begin
                    reset_meta <= 3'b000;
                    reset_sync <= reset_meta;
                end
        end
        assign ser_reset = reset_sync;
    end else begin : g_pixel_reset
        assign ser_reset = {3{~resetn}};
    end
endgenerate
wire [2:0] tmds_serial;

OSER10 ser0 (
    .Q  (tmds_serial[0]),
    .D0 (tmds_ch0[0]), .D1 (tmds_ch0[1]), .D2 (tmds_ch0[2]), .D3 (tmds_ch0[3]),
    .D4 (tmds_ch0[4]), .D5 (tmds_ch0[5]), .D6 (tmds_ch0[6]), .D7 (tmds_ch0[7]),
    .D8 (tmds_ch0[8]), .D9 (tmds_ch0[9]),
    .PCLK(clk_pix), .FCLK(clk_pix5), .RESET(ser_reset[0])
);

OSER10 ser1 (
    .Q  (tmds_serial[1]),
    .D0 (tmds_ch1[0]), .D1 (tmds_ch1[1]), .D2 (tmds_ch1[2]), .D3 (tmds_ch1[3]),
    .D4 (tmds_ch1[4]), .D5 (tmds_ch1[5]), .D6 (tmds_ch1[6]), .D7 (tmds_ch1[7]),
    .D8 (tmds_ch1[8]), .D9 (tmds_ch1[9]),
    .PCLK(clk_pix), .FCLK(clk_pix5), .RESET(ser_reset[1])
);

OSER10 ser2 (
    .Q  (tmds_serial[2]),
    .D0 (tmds_ch2[0]), .D1 (tmds_ch2[1]), .D2 (tmds_ch2[2]), .D3 (tmds_ch2[3]),
    .D4 (tmds_ch2[4]), .D5 (tmds_ch2[5]), .D6 (tmds_ch2[6]), .D7 (tmds_ch2[7]),
    .D8 (tmds_ch2[8]), .D9 (tmds_ch2[9]),
    .PCLK(clk_pix), .FCLK(clk_pix5), .RESET(ser_reset[2])
);

// Gowin LVDS output buffers (ELVDS on a 3.3 V bank)
ELVDS_OBUF tmds_bufds [3:0] (
    .I  ({clk_pix,    tmds_serial}),
    .O  ({tmds_clk_p, tmds_d_p}),
    .OB ({tmds_clk_n, tmds_d_n})
);

endmodule
