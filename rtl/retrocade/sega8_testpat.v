//
// sega8_testpat.v - test picture at console timing for the HDMI path, shown before a cartridge runs.
//
// Same cadence as sega8_machine at 26.87 MHz: three pixels per 15 clocks, 342 dots x 262 lines,
// visible dots 1..256 and lines 0..191, outputs registered on the pixel enable like the machine's.
// Picture: eight colour bars (white, yellow, cyan, green, magenta, red, blue, black) over the first
// 128 lines, a grey ramp below, and a one pixel white frame so cropping and 3x scaling are visible.
//
module sega8_testpat (
    input  wire        clk,
    input  wire        resetn,
    output wire        pixel_ce,
    output reg  [8:0]  x, y,
    output reg  [11:0] rgb,        // 4:4:4
    output reg         hblank, vblank
);
    reg [3:0] phase = 0;
    always @(posedge clk)
        if (!resetn || phase == 14) phase <= 0;
        else phase <= phase + 1'b1;
    assign pixel_ce = resetn && (phase == 0 || phase == 5 || phase == 10);

    reg [8:0] dot = 0, line = 0;
    wire visible_x = dot >= 1 && dot <= 256;
    wire visible_y = line < 192;
    wire [7:0] px = dot[7:0] - 8'd1;           // 0..255 while visible
    wire [2:0] bar = px[7:5];
    wire [3:0] ramp = px[7:4];
    wire edge_px = px == 0 || px == 255 || line == 0 || line == 191;
    reg [11:0] bars;
    always @* case (bar)
        0: bars = 12'hfff; 1: bars = 12'hff0; 2: bars = 12'h0ff; 3: bars = 12'h0f0;
        4: bars = 12'hf0f; 5: bars = 12'hf00; 6: bars = 12'h00f; default: bars = 12'h000;
    endcase
    always @(posedge clk) begin
        if (!resetn) begin
            dot <= 0; line <= 0; x <= 0; y <= 0; hblank <= 1; vblank <= 1; rgb <= 0;
        end else if (pixel_ce) begin
            dot <= dot == 341 ? 9'd0 : dot + 1'b1;
            if (dot == 341) line <= line == 261 ? 9'd0 : line + 1'b1;
            x <= dot;
            y <= line;
            hblank <= !visible_x;
            vblank <= !visible_y;
            rgb <= !(visible_x && visible_y) ? 12'd0 :
                   edge_px ? 12'hfff :
                   line < 128 ? bars : {ramp, ramp, ramp};
        end
    end
endmodule
