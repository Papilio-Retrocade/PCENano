`timescale 1ns/1ps
// Game Gear "LCD 3x" mode of sega8_video: a synthetic console picture at the machine's timing
// (342 x 262 dots, 3 pixels per 15 clocks, LCD window dots 49..208 and lines 24..167, black
// outside) must come out as 480 x 432 pixels at x 80..559, y 24..455, every source pixel 3x3.
module tb_sega8_video;
    reg clk = 0, clk_pixel = 0;
    always #18.608 clk = !clk;            // 26.870 MHz
    always #16.103 clk_pixel = !clk_pixel; // 31.05 MHz, not phase related
    reg [3:0] phase = 0;
    reg resetn = 0, pixel_resetn = 0;
    initial begin repeat (10) @(posedge clk); resetn = 1; repeat(10) @(posedge clk_pixel); pixel_resetn = 1; end
    always @(posedge clk) if (!resetn || phase == 14) phase <= 0; else phase <= phase + 1'b1;
    wire ce = resetn && (phase == 0 || phase == 5 || phase == 10);

    reg [8:0] dot = 0, line = 0, x = 0, y = 0;
    reg [11:0] rgb = 0;
    reg hblank = 1, vblank = 1;
    parameter GG3X = 1;
    function [11:0] pix(input [8:0] px, input [8:0] py);
        pix = 12'h111 + (px * 7 + py * 13) % 4000;
    endfunction
    wire vis_x = dot >= 1 && dot <= 256, vis_y = line < 192;
    wire lcd = dot >= 49 && dot <= 208 && line >= 24 && line < 168;
    always @(posedge clk) if (ce) begin
        dot <= dot == 341 ? 0 : dot + 1;
        if (dot == 341) line <= line == 261 ? 0 : line + 1;
        x <= dot; y <= line;
        hblank <= !vis_x; vblank <= !vis_y;
        rgb <= vis_x && vis_y && (GG3X ? lcd : 1'b1) ? pix(dot, line) : 12'd0;
    end

    wire [23:0] out_rgb;
    wire hs, vs, de;
    wire [10:0] pixel_x;
    wire [9:0] pixel_y, frame_height;
    wire [10:0] osd_x; wire [9:0] osd_y; wire osd_de;
    sega8_video scaler (
        .clk(clk), .resetn(resetn), .ce(ce), .hblank(hblank), .vblank(vblank), .rgb(rgb),
        .active_top(GG3X ? 10'd498 : 10'd48), .pal(1'b0), .gg3x(GG3X != 0), .src_x(x), .src_y(y), .lcd_top(9'd24),
        .clk_pixel(clk_pixel), .pixel_resetn(pixel_resetn), .zoom(2'd1), .scanline(2'd0),
        .overlay(1'b0), .overlay_rgb(24'd0), .osd_x(osd_x), .osd_y(osd_y), .osd_de(osd_de),
        .out_rgb(out_rgb), .hs(hs), .vs(vs), .de(de), .pixel_x(pixel_x), .pixel_y(pixel_y),
        .frame_height(frame_height)
    );

    integer frame = 0, bad = 0, lit = 0, dark_ok = 0;
    reg [9:0] last_y = 0;
    reg [11:0] want12;
    reg [23:0] want;
    always @(posedge clk_pixel) begin
        if (pixel_y < last_y) frame <= frame + 1;
        last_y <= pixel_y;
        if (frame == 4 && de) begin
            if (pixel_x >= 80 && pixel_x < 560 && pixel_y >= 24 && pixel_y < 456) begin
                want12 = pix(49 + (pixel_x - 80) / 3, 24 + (pixel_y - 24) / 3);
                want = {want12[11:8], want12[11:8], want12[7:4], want12[7:4], want12[3:0], want12[3:0]};
                lit = lit + 1;
            end else begin
                want = 24'd0;
                dark_ok = dark_ok + 1;
            end
            if (out_rgb !== want) begin
                bad = bad + 1;
                if (bad < 12) $display("MISMATCH out(%0d,%0d) got %h want %h", pixel_x, pixel_y, out_rgb, want);
            end
        end
        if (frame == 5) begin
            $display("frame_height=%0d lit pixels checked=%0d (expect 207360) dark pixels=%0d mismatches=%0d", frame_height, lit, dark_ok, bad);
            if (bad == 0 && lit == 207360) $display("PASS GG LCD 3x: 480x432 at (80,24), every source pixel 3x3, border black");
            else $fatal(1, "FAIL GG LCD 3x");
            $finish;
        end
    end
    initial begin #400000000; $fatal(1, "video test timed out (frame=%0d)", frame); end
endmodule
