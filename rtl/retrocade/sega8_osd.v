//
// sega8_osd.v - FPGA-Companion OSD for the Sega 8-bit core (copy of pce_osd.v with an osd_enabled output).
//
// Derived from MiSTle-Dev/snescore src/mistle/osd_u8g2.v (Till Harbaum). The
// memory layout and the data protocol are unchanged: 1024 bytes = 128 x 64
// pixels in the layout of a 128x64 OLED, as u8g2 on the ESP32 writes it.
//
// Changed for PCENano: the overlay is not placed in a 256 x 224 console picture
// but on the 640 x 480 HDMI picture of video_scandoubler, every OSD pixel is
// drawn as 4 x 4 screen pixels (the 512 x 256 window sits at x 64..575,
// y 112..367). osd_x/osd_y are the real screen coordinates of the pixel clock.
//
module sega8_osd (
    input         clk,
    input         reset,

    input         data_in_strobe,
    input         data_in_start,
    input  [7:0]  data_in,

    input         osd_clk,       // pixel clock
    input  [10:0] osd_x,         // 0..639
    input  [9:0]  osd_y,         // 0..479
    input         osd_de,
    output        osd_enabled,   // the OSD is shown (anywhere on the screen)
    output        osd_enable,    // inside the window and the OSD is shown
    output        osd_pix        // 1 = foreground pixel
);

reg enabled;

localparam [10:0] X0 = 11'd64;
localparam [9:0]  Y0 = 10'd112;

wire [10:0] ox = osd_x - X0;
wire [9:0]  oy = osd_y - Y0;
wire in_win = osd_de && osd_x >= X0 && osd_x < X0 + 11'd512 &&
                        osd_y >= Y0 && osd_y < Y0 + 10'd256;
assign osd_enable = enabled && in_win;
assign osd_enabled = enabled;

// 1024 bytes = 8192 pixels = 128 x 64 pixels
reg [7:0] buffer [0:1023];

reg [9:0] data_cnt;
reg [7:0] command;
reg data_addr_state;

always @(posedge clk) begin
    if (reset) begin
        enabled <= 1'b0;
    end else if (data_in_strobe) begin
        if (data_in_start) begin
            command <= data_in;
            data_addr_state <= 1'b1;
            data_cnt <= 10'd0;
        end else begin
            data_addr_state <= 1'b0;

            // OSD command 1: show or hide the OSD
            if ((command == 8'd1) && data_addr_state)
                enabled <= data_in[0];

            // OSD command 2: display data for the given tile
            if (command == 8'd2) begin
                if (data_addr_state)
                    data_cnt <= { data_in[6:0], 3'b000 };
                else begin
                    buffer[data_cnt] <= data_in;
                    data_cnt <= data_cnt + 10'd1;
                end
            end
        end
    end
end

// The byte is fetched one screen pixel ahead, the column it holds is the one
// of the next pixel.
wire [10:0] oxn   = ox + 11'd1;
wire [6:0]  hpixn = oxn[8:2];       // OSD column of the next screen pixel
wire [5:0]  vpix  = oy[7:2];        // OSD row

reg [7:0] buffer_byte;
reg [2:0] vbit;
always @(posedge osd_clk) begin
    buffer_byte <= buffer[{ vpix[5:3], hpixn }];
    vbit        <= vpix[2:0];
end
assign osd_pix = buffer_byte[vbit];

endmodule
