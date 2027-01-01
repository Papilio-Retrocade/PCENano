`timescale 1ns/1ps
// System test of the Retrocade top level (top_retrocade_sega8) against an SDRAM model that checks
// the chip's timing in nanoseconds: SD sector source -> sega8_loader -> sega8_sdram16 -> SDRAM ->
// cartridge reads by the real sega8_machine -> sega8_video (Game Gear LCD 3x or full 640 wide view).
//
// Only the board's clock/serialiser primitives are replaced (stubs at the end), and the SD card
// controller's output is forced with a fake sector source, as the Companion would mount a file.
// PCEGT's diagnostic cartridges (sim/sega8_roms.py) are the games.
module tb_sega8_retro;
    reg clk = 0;
    always #18.608 clk = !clk;                 // 26.870 MHz
    wire sdclk, cs, ras, cas, we;
    wire [15:0] dq;
    wire [12:0] a;
    wire [1:0] ba, dqm;
    wire sdcmd; wire [3:0] sddat;
    pullup (sdcmd); pullup (sddat[0]); pullup (sddat[1]); pullup (sddat[2]); pullup (sddat[3]);

    top_retrocade_sega8 dut (
        .sys_clk(clk), .sdclk(), .sdcmd(sdcmd), .sddat(sddat),
        .mcu_clk(1'b0), .mcu_ss(1'b1), .mcu_dout(), .mcu_din(1'b0), .mcu_intn(),
        .O_sdram_clk(sdclk), .O_sdram_cs_n(cs), .O_sdram_cas_n(cas), .O_sdram_ras_n(ras),
        .O_sdram_wen_n(we), .IO_sdram_dq(dq), .O_sdram_addr(a), .O_sdram_ba(ba), .O_sdram_dqm(dqm),
        .tmds_clk_p(), .tmds_clk_n(), .tmds_d_p(), .tmds_d_n()
    );
    sdram_model_sega8 ram (.DQ(dq), .A(a), .BA(ba), .nCS(cs), .nRAS(ras), .nCAS(cas), .nWE(we),
                           .CLK(sdclk), .DQM(dqm));

    // ---- fake SD card: serves `image` sector by sector to the loader -------------------------
    reg [7:0] image [0:262143];
    integer   image_len = 0;
    reg       f_mounted = 0, f_busy = 0, f_done = 0, f_outen = 0;
    reg [23:0] f_size = 0;
    reg [7:0]  f_target = 0;
    reg [8:0]  f_outaddr = 0;
    reg [7:0]  f_outdata = 0;
    initial begin
        force dut.u_companion.image_mounted = f_mounted;
        force dut.u_companion.image_size    = f_size;
        force dut.u_companion.image_target  = f_target;
        force dut.u_companion.sd_busy       = f_busy;
        force dut.u_companion.sd_done       = f_done;
        force dut.u_companion.sd_outen      = f_outen;
        force dut.u_companion.sd_outaddr    = f_outaddr;
        force dut.u_companion.sd_outdata    = f_outdata;
    end
    integer idx;
    reg [31:0] sec;
    always @(posedge clk) begin
        f_done <= 0; f_outen <= 0;
        if (dut.u_companion.loader.sd_rd && !f_busy) begin
            sec = dut.u_companion.loader.sd_sector;
            f_busy <= 1;
            repeat (20) @(posedge clk);
            for (idx = 0; idx < 512; idx = idx + 1) begin
                f_outen <= 1; f_outaddr <= idx;
                f_outdata <= (sec * 512 + idx < image_len) ? image[sec * 512 + idx] : 8'h00;
                @(posedge clk);
                repeat (2) @(posedge clk);
            end
            f_outen <= 0;
            @(posedge clk);
            f_done <= 1; f_busy <= 0;
        end
    end

    task mount(input integer len, input [7:0] target);
        begin
            image_len = len; f_size = len; f_target = target;
            @(posedge clk); f_mounted <= 1; @(posedge clk); f_mounted <= 0;
        end
    endtask

    reg [7:0] rom8 [0:8191];
    integer fails = 0;
    task read_rom(input string path);
        integer fd, n;
        begin
            fd = $fopen(path, "rb");
            if (!fd) $fatal(1, "missing %s (run sim/sega8_roms.py)", path);
            n = $fread(rom8, fd);
            $fclose(fd);
            if (n != 8192) $fatal(1, "invalid cartridge %s (%0d bytes)", path, n);
        end
    endtask
    task check(input bit cond, input string what);
        begin
            if (!cond) begin fails = fails + 1; $display("FAIL: %0s", what); end
            else $display("ok:   %0s", what);
        end
    endtask

    // compare SDRAM contents against what was loaded (rom = image from offset `skip`)
    task verify_sdram(input integer skip, input integer len);
        integer i, bad;
        reg [15:0] w;
        reg [7:0] got;
        begin
            bad = 0;
            for (i = 0; i < len; i = i + 1) begin
                w = ram.mem[i >> 1];
                got = i[0] ? w[15:8] : w[7:0];
                if (got !== image[skip + i]) begin
                    if (bad < 5) $display("  SDRAM byte %0d: got %h want %h", i, got, image[skip + i]);
                    bad = bad + 1;
                end
            end
            check(bad == 0, $sformatf("SDRAM holds all %0d loaded bytes", len));
        end
    endtask

    task load_and_wait(input integer len, input [7:0] target);
        begin
            mount(len, target);
            wait (dut.loading);
            wait (!dut.loading && dut.image_valid);
            wait (dut.running);
            repeat (20) @(posedge clk);
        end
    endtask

    // ---- picture checks (as tb_sega8_roms.sv, on the Retrocade scaler's final RGB bus) ---------
    task native_line(input integer line_no, input bit gg, input [23:0] color);
        integer i;
        reg inside_lcd;
        begin
            wait (dut.machine.x == 0 && dut.machine.y == line_no);
            for (i = 1; i <= 256; i = i + 1) begin
                wait (dut.machine.x == i);
                @(negedge clk);
                inside_lcd = !gg || (i >= 49 && i <= 208 && line_no >= 24 && line_no < 168);
                if (dut.rgb !== (inside_lcd ? color : 24'd0) || dut.hblank || dut.vblank) begin
                    $display("FAIL: native (%0d,%0d): got %h expected %h", i, line_no, dut.rgb, inside_lcd ? color : 24'd0);
                    fails = fails + 1; i = 1000;
                end
            end
            if (i < 1000) $display("ok:   native line %0d %h (gg=%0d)", line_no, color, gg);
        end
    endtask
    // HDMI output line: lit span [x0, x1) shows `color`, everything else black
    task output_line(input integer y, input integer x0, input integer x1, input [23:0] color);
        integer i;
        reg lit;
        begin
            wait (dut.pixel_x == 0 && dut.pixel_y == y);
            for (i = 0; i < 640; i = i + 1) begin
                wait (dut.pixel_x == i);
                @(negedge dut.clk_pixel);
                lit = i >= x0 && i < x1;
                if (!dut.de || dut.out_rgb !== (lit ? color : 24'd0)) begin
                    $display("FAIL: HDMI line %0d x=%0d rgb=%h expected=%h", y, i, dut.out_rgb, lit ? color : 24'd0);
                    fails = fails + 1; i = 1000;
                end
            end
            if (i < 1000) $display("ok:   HDMI line %0d lit %0d..%0d %h", y, x0, x1 - 1, color);
        end
    endtask

    reg [11:0] pad = 0;
    initial force dut.joy1 = pad;
    integer k, n;
    reg [7:0] cm_rom_8;
    initial begin
        force dut.joy2 = 12'h000;
        $display("--- SDRAM initialisation");
        wait (dut.sdram_init_done);
        check(ram.mrs_ok == 1 && ram.refreshes >= 2, "SDRAM initialised (PRECHARGE, 2 refreshes, mode register)");
        repeat (5) @(posedge clk);

        // test picture before any cartridge
        wait (dut.use_pat);
        check(dut.use_pat && !dut.running, "colour bars are shown while no cartridge runs");

        // ---------- Master System: 8 KiB test cartridge, no header ----------
        read_rom("sim/gen/sega8r/palette-start.sms");
        for (k = 0; k < 8192; k = k + 1) image[k] = rom8[k];
        $display("--- load palette-start.sms (8192 bytes, Master System file selector, index 1)");
        load_and_wait(8192, 8'd1);
        verify_sdram(0, 8192);
        check(dut.rom_mask == 22'h1fff && dut.rom_last == 22'h1fff, "mirror mask 1FFF, last address 1FFF");
        check(dut.game_gear == 0 && dut.codemasters == 0, "Master System, not Codemasters");
        check(dut.mapper_l == 8'd0, "Auto board = Sega (0)");
        native_line(8, 0, 24'haa5500);
        output_line(250, 0, 640, 24'haa5500);
        pad = 12'h008; force dut.joy1 = pad;             // joy[3] = Start = SMS Pause
        native_line(14, 0, 24'h0000ff);
        output_line(250, 0, 640, 24'h0000ff);
        $display("PASS .sms: load, SDRAM reads, SMS CRAM, Pause NMI, 640 wide HDMI");
        pad = 0; force dut.joy1 = pad;

        // ---------- Game Gear: same cartridge size, with a 512 byte copier header (16 KiB + 512) ----------
        read_rom("sim/gen/sega8r/palette-start.gg");
        for (k = 0; k < 512; k = k + 1) image[k] = 8'haa;
        for (k = 0; k < 16384; k = k + 1) image[512 + k] = (k < 8192) ? rom8[k] : 8'h00;
        $display("--- load palette-start.gg behind a 512 byte copier header (16896 bytes, Game Gear selector, index 0)");
        load_and_wait(16896, 8'd0);
        verify_sdram(512, 16384);
        check(dut.rom_mask == 22'h3fff && dut.rom_last == 22'h3fff, "header skipped: mask 3FFF, last 3FFF");
        check(dut.game_gear == 1 && dut.gg_l == 1, "Game Gear mode from the file selector");
        native_line(23, 1, 24'h1155bb);
        native_line(24, 1, 24'h1155bb);
        output_line(250, 80, 560, 24'h1155bb);           // LCD 3x: 480 wide
        pad = 12'h008; force dut.joy1 = pad;             // Start
        native_line(32, 1, 24'h22cc33);
        output_line(250, 80, 560, 24'h22cc33);
        native_line(167, 1, 24'h22cc33);
        native_line(168, 1, 24'h22cc33);
        output_line(24, 80, 560, 24'h22cc33);            // first and last LCD 3x line
        output_line(455, 80, 560, 24'h22cc33);
        output_line(23, 0, 0, 24'h22cc33);               // black above
        output_line(456, 0, 0, 24'h22cc33);              // black below
        $display("PASS .gg: header skip, load, 12-bit CRAM, 160x144 LCD, Start, LCD 3x on HDMI");
        pad = 0; force dut.joy1 = pad;

        // zoom "full frame": 640 wide view with the black border of the LCD mask
        force dut.cfg_gg_zoom = 1'b1;
        repeat (2000000) @(posedge clk);
        output_line(250, 120, 520, 24'h22cc33);          // dots 49..208 of 256 at 2.5x: pixels 120..519
        release dut.cfg_gg_zoom;

        // ---------- Codemasters detection and the Board menu override ----------
        for (k = 0; k < 32768; k = k + 1) image[k] = (k < 8192) ? rom8[k] : 8'h00;
        image[16'h7fe0] = 8'h05; image[16'h7fe3] = 8'h94; image[16'h7fef] = 8'h00;
        $display("--- load a 32 KiB image with a Codemasters header (Master System selector)");
        load_and_wait(32768, 8'd1);
        check(dut.codemasters == 1 && dut.mapper_l == 8'd2, "Codemasters header rule matched, Auto picks board 2");
        image[16'h7fe3] = 8'h96;
        wait (!dut.media_pend);                         // the previous cartridge has run 32 clocks: media_change is low again
        dut.machine.cart_ram.mem[5] = 8'h5a; dut.machine.cart_ram.mem[15'h7fff] = 8'ha5;   // pretend the last game saved
        load_and_wait(32768, 8'd1);
        wait (!dut.ram_clearing && !dut.media_pend);   // the sweep holds the console in reset for 32768 clocks
        check(dut.machine.cart_ram.mem[5] == 8'h00 && dut.machine.cart_ram.mem[15'h7fff] == 8'h00, "new cartridge wipes the cartridge RAM");
        check(dut.codemasters == 0 && dut.mapper_l == 8'd0, "0x96 does not match, Auto picks Sega");
        image[16'h7fe3] = 8'h93; image[16'h7fe0] = 8'h0a;
        load_and_wait(32768, 8'd1);
        check(dut.codemasters == 0, "low nibble 0xA does not match");
        image[16'h7fe0] = 8'h09; image[16'h7fef] = 8'h01;
        load_and_wait(32768, 8'd1);
        check(dut.codemasters == 0, "ROM[7FEF] != 0 does not match");
        force dut.cfg_board = 5'd6;                       // "SMS-mode GG" entry
        force dut.game_reset = 1'b1; repeat (4) @(posedge clk); release dut.game_reset;
        repeat (20) @(posedge clk);
        force dut.game_reset = 1'b1; repeat (4) @(posedge clk); release dut.game_reset;
        repeat (4) @(posedge clk);
        check(dut.mapper_l == 8'h80, "Board = SMS-mode GG sets mapper bit 7");
        force dut.cfg_board = 5'd5;
        force dut.game_reset = 1'b1; repeat (4) @(posedge clk); release dut.game_reset;
        repeat (4) @(posedge clk);
        check(dut.mapper_l == 8'd23, "Board = EEPROM sets mapper 23");
        release dut.cfg_board;

        $display("SDRAM model: %0d activates, %0d reads, %0d writes, %0d refreshes, %0d timing/protocol errors",
                 ram.acts, ram.reads, ram.writes, ram.refreshes, ram.errors);
        check(ram.errors == 0, "SDRAM model saw no timing or protocol violation");
        if (fails == 0) $display("PASS tb_sega8_retro: all checks");
        else $fatal(1, "tb_sega8_retro: %0d checks failed", fails);
        $finish;
    end
    initial begin #400000000; $fatal(1, "system test timed out (loading=%b running=%b)", dut.loading, dut.running); end
endmodule

// ---- stubs for the board's primitives -----------------------------------------------------------
module sega8_pll(input clkin, output mclk, clk_sdram, clk_z80, clk_serial, locked, video_locked,
                 output reg clk_pixel = 0);
    assign mclk = 0, clk_sdram = 0, clk_z80 = clkin, clk_serial = 0, locked = 1, video_locked = 1;
    always #16.103 clk_pixel = !clk_pixel;
endmodule
module OSER10(output Q, input D0,D1,D2,D3,D4,D5,D6,D7,D8,D9,PCLK,FCLK,RESET);
    assign Q = D0;
endmodule
module ELVDS_OBUF(input I, output O, OB);
    assign O = I, OB = ~I;
endmodule
// behavioural replacement of the Gowin DPB IP (512 x 8 true dual port); the sd_card is forced in this test anyway
module sector_dpram (output reg [7:0] douta, doutb, input clka, ocea, cea, reseta, wrea, clkb, oceb, ceb, resetb, wreb,
                     input [8:0] ada, input [7:0] dina, input [8:0] adb, input [7:0] dinb);
    reg [7:0] m [0:511];
    always @(posedge clka) begin if (wrea) m[ada] <= dina; douta <= m[ada]; end
    always @(posedge clkb) begin if (wreb) m[adb] <= dinb; doutb <= m[adb]; end
endmodule
