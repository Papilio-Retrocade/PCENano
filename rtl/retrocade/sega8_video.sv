// sega8_video.sv - derived from rtl/tang/megadrive_video.sv for the Sega 8-bit core.
//
// Differences from megadrive_video:
//   * `active_top` is 10 bits wide (the output line that the first console line gets).
//   * Game Gear "LCD 3x" mode (gg3x): the central 160x144 LCD window of the console picture is
//     stored in a 64 line ring buffer (BSRAM) and shown at 3x (480x432) in the middle of the
//     640x480 picture. The console lines still arrive two output lines apart, but 3x needs three
//     output lines per source line, so the first console line is placed 26 output lines
//     before the top of the frame (`active_top` = 498) and the display is the lines
//     24 + 3m ... that the ring buffer holds until they are shown. At most about 50 lines are
//     buffered. Everything else (line-locked output, OSD, scanlines, normal modes) is unchanged.
//
// Original header:
// Two 512-pixel lines fit in one BSRAM. No frame buffer or interpolation.
// Each 3420-MCLK console line becomes two fixed H_TOTAL-pixel output lines;
// the board's 494/855 pixel/console clock ratio makes 3420 MCLKs exactly
// 2*988 pixel clocks. The output free-runs and console lines only steer its
// phase, so a lost or early line resynchronizes once instead of tearing.
module sega8_video #(
    parameter H_TOTAL = 988
) (
    input wire clk, resetn, ce, hblank, vblank,
    input wire [11:0] rgb,
    input wire [9:0] active_top,
    input wire pal,
    input wire gg3x,                 // Game Gear LCD 3x view
    input wire [8:0] src_x, src_y,   // console coordinates of `rgb` (registered with it)
    input wire [8:0] lcd_top,        // first LCD line (24 in 192 line mode)
    input wire clk_pixel, pixel_resetn,
    input wire [1:0] zoom, scanline,
    input wire overlay,
    input wire [23:0] overlay_rgb,
    output wire [10:0] osd_x,
    output wire [9:0] osd_y,
    output wire osd_de,
    output reg [23:0] out_rgb,
    output reg hs, vs, de,
    output reg [10:0] pixel_x,
    output reg [9:0] pixel_y,
    output wire [9:0] frame_height
);
    (* syn_ramstyle = "block_ram" *) reg [11:0] lines [0:1023];
    reg blank_d = 1, vblank_d = 1, line_vblank = 1, ce_d = 0;
    reg bank = 0, line_toggle = 0;
    reg [8:0] write_x = 0;
    reg line_h40 = 0;
    reg frame_pending = 1, line_first = 0, line_valid = 0;
    wire line_start = !hblank && blank_d;
    wire line_active = line_start ? !vblank : !line_vblank;
    integer i;
    initial for (i = 0; i < 1024; i = i + 1) lines[i] = 0;
    always @(posedge clk) begin
        blank_d <= hblank;
        vblank_d <= vblank;
        ce_d <= ce;
        if (line_start) line_vblank <= vblank;
        if (!resetn) begin
            write_x <= 0;
            bank <= 0;
            line_toggle <= 0;
            frame_pending <= 1;
            line_first <= 0;
            line_valid <= 0;
            line_vblank <= 1;
        end else begin
            if (vblank_d && !vblank) frame_pending <= 1;
            if (ce_d && !hblank && line_active && write_x < 320) begin
                lines[{bank, write_x}] <= rgb;
                write_x <= write_x + 1'b1;
            end
            if (hblank && !blank_d) begin
                line_h40 <= write_x > 256;
                line_valid <= write_x != 0;
                line_first <= frame_pending && write_x != 0;
                if (write_x != 0) frame_pending <= 0;
                write_x <= 0;
                bank <= ~bank;
                line_toggle <= ~line_toggle;
            end
        end
    end

    // ---- Game Gear LCD ring buffer: 64 lines x 160 pixels x 12 bit ----------------------------
    localparam [13:0] RING_LINES_PX = 14'd10240;          // 64 * 160
    (* syn_ramstyle = "block_ram" *) reg [11:0] ring [0:10239];
    reg [13:0] wr_base = 0;
    wire lcd_x_ok = src_x >= 9'd49 && src_x <= 9'd208;
    wire lcd_y_ok = src_y >= lcd_top && src_y < lcd_top + 9'd144;
    wire [13:0] ring_wa = wr_base + {5'd0, src_x - 9'd49};
    always @(posedge clk) begin
        if (ce_d && gg3x && lcd_x_ok && lcd_y_ok) begin
            ring[ring_wa] <= rgb;
            if (src_x == 9'd208)
                wr_base <= (wr_base == RING_LINES_PX - 14'd160) ? 14'd0 : wr_base + 14'd160;
        end
        if (!gg3x || !resetn || (ce_d && src_y < lcd_top)) wr_base <= 0;
    end

    reg [2:0] sync_line = 0, sync_bank = 0;
    reg [1:0] zoom_meta = 0, zoom_pix = 0, scan_meta = 0, scan_pix = 0;
    reg first_meta = 0, valid_meta = 0, h40_meta = 0;
    reg [9:0] top_meta = 0, top_pix = 0;
    reg pal_meta = 0, pal_pix = 0;
    reg gg_meta = 0, gg_pix = 0;
    // reader: output line y in 24..455 shows ring line (y-24)/3, pixel x in 80..559 shows (x-80)/3
    reg [13:0] rd_base = 0;
    reg [1:0] rd_k = 0;
    reg [7:0] gs = 0;
    reg [1:0] gf = 0;
    reg [11:0] ring_q;
    reg [2:0] gg_pipe = 0;
    reg frame_long = 1;
    reg [8:0] source_lines = 0;
    reg frame_seen = 0;
    reg [10:0] x = 0;
    reg [9:0] y = 0;
    wire gg_win_y = y >= 10'd24 && y < 10'd456;
    wire gg_win_x = x >= 11'd80 && x < 11'd560;
    wire gg_win = gg_pix && gg_win_y && gg_win_x;
    reg half = 0, read_valid = 0, read_bank = 0;
    reg read_h40 = 0;
    wire [8:0] read_width = read_h40 ? 9'd320 : 9'd256;
    reg [8:0] source = 0;
    reg [2:0] fraction = 0;
    wire integer_256 = zoom_pix == 0 && read_width <= 256;
    wire game_window = x >= (integer_256 ? 11'd64 : 11'd0) &&
                       x < (integer_256 ? 11'd576 : 11'd640);
    reg [11:0] read_rgb;
    reg [2:0] active_pipe = 0, hs_pipe = 0, vs_pipe = 0, game_pipe = 0, dark_pipe = 0;
    reg [10:0] x0, x1, x2;
    reg [9:0] y0, y1, y2;
    reg [11:0] color0, color1;
    wire line_event = sync_line[2] ^ sync_line[1];
    localparam [10:0] X_LAST = H_TOTAL - 1;
    // A console line normally arrives LOCK_LEAD pixels before a pair starts;
    // anything outside the window forces a resynchronization.
    localparam [10:0] LOCK_LEAD = 12;
    localparam [10:0] LOCK_WINDOW = 24;
    reg event_pending = 0;
    wire line_end = x == X_LAST;
    wire event_locked = half && x >= H_TOTAL - LOCK_WINDOW;
    wire apply_line = line_end && half && (event_pending || line_event);
    wire [9:0] next_y = y == frame_height - 1'b1 ? 10'd0 : y + 1'b1;
    wire next_frame_long = frame_seen && first_meta ? source_lines[0] : frame_long;
    wire [9:0] frame_height_now = pal_pix ?
                                  (next_frame_long ? 10'd626 : 10'd624) :
                                  (next_frame_long ? 10'd526 : 10'd524);
    assign osd_x = x;
    assign osd_y = y;
    assign osd_de = x < 640 && y < 480;
    assign frame_height = frame_height_now;

    function [7:0] attenuate(input [3:0] color, input dark, input [1:0] strength);
        reg [7:0] value;
        begin
            value = {color, color};
            case (dark ? strength : 2'b0)
                1: attenuate = value - (value >> 2);
                2: attenuate = value >> 1;
                3: attenuate = 0;
                default: attenuate = value;
            endcase
        end
    endfunction
    always @(posedge clk_pixel) begin
        sync_line <= {sync_line[1:0], line_toggle};
        sync_bank <= {sync_bank[1:0], bank};
        first_meta <= line_first;
        valid_meta <= line_valid;
        h40_meta <= line_h40;
        zoom_meta <= zoom;
        zoom_pix <= zoom_meta;
        scan_meta <= scanline;
        scan_pix <= scan_meta;
        top_meta <= active_top;
        top_pix <= top_meta;
        pal_meta <= pal;
        pal_pix <= pal_meta;
        gg_meta <= gg3x;
        gg_pix <= gg_meta;
        // once per output line, when x is 0 and y is already the new line
        if (x == 0) begin
            if (y == 10'd24) begin
                rd_k <= 0;
                rd_base <= 0;
            end else if (y > 10'd24 && y < 10'd456) begin
                if (rd_k == 2) begin
                    rd_k <= 0;
                    rd_base <= (rd_base == RING_LINES_PX - 14'd160) ? 14'd0 : rd_base + 14'd160;
                end else rd_k <= rd_k + 1'b1;
            end
        end
        if (!gg_win_x) begin
            gs <= 0;
            gf <= 0;
        end else if (gf == 2) begin
            gf <= 0;
            gs <= gs + 1'b1;
        end else gf <= gf + 1'b1;
        ring_q <= ring[rd_base + {6'd0, gs}];
        gg_pipe <= {gg_pipe[1:0], gg_win};
        if (line_event) event_pending <= 1;
        if (line_event && !event_locked) begin
            x <= H_TOTAL - LOCK_LEAD;
            y[0] <= 1'b1;
            half <= 1;
        end else if (line_end) begin
            x <= 0;
            half <= ~half;
            y <= next_y;
            if (apply_line) begin
                event_pending <= 0;
                read_bank <= ~sync_bank[1];
                // Source fields stay unchanged for the whole console line, so
                // sampling them a few pixels after the event is safe.
                read_h40 <= h40_meta;
                read_valid <= valid_meta;
                if (frame_seen) source_lines <= source_lines + 1'b1;
                if (first_meta) begin
                    y <= top_pix;
                    if (frame_seen)
                        frame_long <= source_lines[0];
                    source_lines <= 1;
                    frame_seen <= 1;
                end
            end
        end else x <= x + 1'b1;
        if (line_end || !game_window) begin
            source <= 0;
            fraction <= 0;
        end else if (game_window) begin
            if (read_width <= 256 && zoom_pix != 0) begin
                // Five output pixels cover two input pixels: repeat 3, then 2.
                if (fraction == 2 || fraction == 4) source <= source + 1'b1;
                fraction <= fraction == 4 ? 0 : fraction + 1'b1;
            end else begin
                if (fraction[0]) source <= source + 1'b1;
                fraction <= {2'b0, ~fraction[0]};
            end
        end
        read_rgb <= lines[{read_bank, source}];
        active_pipe <= {active_pipe[1:0], osd_de};
        hs_pipe <= {hs_pipe[1:0], x >= 664 && x < 760};
        vs_pipe <= {vs_pipe[1:0], y >= 490 && y < 496};
        game_pipe <= {game_pipe[1:0], game_window && read_valid && source < read_width};
        dark_pipe <= {dark_pipe[1:0], gg_pix ? rd_k == 2 : half};
        x0 <= x;
        x1 <= x0;
        x2 <= x1;
        y0 <= y;
        y1 <= y0;
        y2 <= y1;
        pixel_x <= x2;
        pixel_y <= y2;
        de <= active_pipe[2];
        hs <= hs_pipe[2];
        vs <= vs_pipe[2];
        if (overlay) out_rgb <= overlay_rgb;
        else out_rgb <= {
            attenuate(color1[11:8], dark_pipe[2], scan_pix),
            attenuate(color1[7:4], dark_pipe[2], scan_pix),
            attenuate(color1[3:0], dark_pipe[2], scan_pix)};
        color1 <= color0;
        if (gg_pix) color0 <= gg_pipe[0] ? ring_q : 12'd0;
        else if (game_pipe[0]) color0 <= read_rgb;
        else color0 <= 0;
        if (!pixel_resetn) begin
            x <= 0;
            y <= 0;
            half <= 0;
            event_pending <= 0;
            active_pipe <= 0;
            read_valid <= 0;
            frame_seen <= 0;
            source_lines <= 0;
            frame_long <= 1;
            out_rgb <= 0;
            de <= 0;
        end
    end
endmodule
