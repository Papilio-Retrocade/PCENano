//
// HuCard ROM read path and VDC address bit 15 in pce_sdram_ctrl_16 (16-bit
// Retrocade SDRAM). Adapted from PCEGT's tb_rom_cache.
//
//  - The ROM cache (32-bit lines + next-line prefetch) must return the right
//    byte for sequential, random and post-reload accesses, and straight-line
//    reads must be mostly wait-free.
//  - A reload (ld_active) must never leave a line from the previous game
//    valid, even when a fill is in flight while it starts.
//  - VDC addresses with bit 15 set read back 0 without corrupting the
//    following slot, and writes to them are dropped.
//
`timescale 1ns/1ps

module tb_rom_cache16;

reg clk = 0;
reg clk_mem = 0;
reg clk_sdram = 0;
reg resetn = 0;

always #11.574 clk = ~clk;                     // 43.2 MHz
always #5.787 clk_mem = ~clk_mem;              // 86.4 MHz
always @(clk_mem) clk_sdram <= #5.787 clk_mem;

wire [15:0] IO_sdram_dq;
wire [12:0] O_sdram_addr;
wire [1:0]  O_sdram_ba;
wire        O_sdram_cs_n, O_sdram_wen_n, O_sdram_ras_n, O_sdram_cas_n;
wire        O_sdram_clk;
wire [1:0]  O_sdram_dqm;

reg         rom_rd = 1'b0;
reg  [21:0] rom_a  = 22'd0;
wire [7:0]  rom_do;
wire        rom_rdy;

reg         ld_wr   = 1'b0;
reg  [22:0] ld_addr = 23'd0;
reg  [7:0]  ld_data = 8'd0;
wire        ld_busy;
reg         ld_active = 1'b0;

reg  [15:0] vram_addr = 16'd0;
reg  [15:0] vram_din  = 16'd0;
reg         vram_rd = 1'b0, vram_we = 1'b0;
wire [15:0] vram_dout;
reg         clkref = 1'b0;
reg  [15:0] vram1_addr = 16'd0;
reg  [15:0] vram1_din  = 16'd0;
reg         vram1_rd = 1'b0, vram1_we = 1'b0;
wire [15:0] vram1_dout;

wire        sdram_init_done;

pce_sdram_ctrl_16 #(.FREQ(86_400_000), .VDC1_BANK(2'd1)) mem (
    .clk           (clk),
    .clk_mem       (clk_mem),
    .clk_sdram     (clk_sdram),
    .clkref        (clkref),
    .refresh_window(1'b0),
    .resetn        (resetn),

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
    .ld_idle       (),
    .ld_active     (ld_active),

    .rom_rd        (rom_rd),
    .rom_a         (rom_a),
    .rom_offset    (23'd0),
    .rom_do        (rom_do),
    .rom_rdy       (rom_rdy),

    .vram_addr     (vram_addr),
    .vram_din      (vram_din),
    .vram_dout     (vram_dout),
    .vram_rd       (vram_rd),
    .vram_we       (vram_we),

    .vram1_addr    (vram1_addr),
    .vram1_din     (vram1_din),
    .vram1_dout    (vram1_dout),
    .vram1_rd      (vram1_rd),
    .vram1_we      (vram1_we),

    .init_done     (sdram_init_done)
);

sdram_model16 sd (
    .DQ   (IO_sdram_dq),
    .A    (O_sdram_addr),
    .BA   (O_sdram_ba),
    .nCS  (O_sdram_cs_n),
    .nWE  (O_sdram_wen_n),
    .nRAS (O_sdram_ras_n),
    .nCAS (O_sdram_cas_n),
    .CLK  (O_sdram_clk),
    .DQM  (O_sdram_dqm),
    .clk  (clk_mem)
);

integer errors = 0;
integer i, cyc, total;

// ROM byte address A lives in SDRAM word A[22:1], byte lane A[0]
function [7:0] pattern;
    input [22:0] a;
    input [7:0]  seed;
    begin
        pattern = a[7:0] ^ a[15:8] ^ seed;
    end
endfunction

task fill_rom;
    input [7:0] seed;
    integer w;
    reg [22:0] a;
    begin
        for (w = 0; w < 8192; w = w + 1) begin
            a = w * 2;
            sd.mem[w] = {pattern(a + 1, seed), pattern(a, seed)};
        end
    end
endtask

// One CPU ROM access: address + read strobe, then hold until rom_rdy.
// Returns the number of clk the access took (2 = cache hit, no wait).
task rom_read;
    input  [21:0] a;
    output [7:0]  d;
    output integer clocks;
    begin
        @(negedge clk);
        rom_a  = a;
        rom_rd = 1'b1;
        @(negedge clk);
        rom_rd = 1'b0;
        @(negedge clk);
        clocks = 2;
        while (!rom_rdy) begin
            @(negedge clk);
            clocks = clocks + 1;
        end
        d = rom_do;
    end
endtask

task check_read;
    input [255:0] label;
    input [21:0]  a;
    input [7:0]   seed;
    reg   [7:0]   d;
    integer       c;
    begin
        rom_read(a, d, c);
        total = total + c;
        if (d !== pattern(a, seed)) begin
            $display("FAIL %0s: ROM[%h] = %h, expected %h", label, a, d,
                     pattern(a, seed));
            errors = errors + 1;
        end
    end
endtask

task loader_write;
    input [22:0] a;
    input [7:0]  d;
    begin
        @(negedge clk);
        while (ld_busy) @(negedge clk);
        ld_addr = a;
        ld_data = d;
        ld_wr   = 1'b1;
        @(negedge clk);
        ld_wr   = 1'b0;
    end
endtask

// Back-to-back VDC slots on a free-running dot clock of DOT clk, like the
// HuC6270: the address moves on every clkref edge S and the data of slot k is
// captured at S+DOT+2 (CAP_CE), i.e. while the next slot's address is already
// up. Every 4th dot is idle so refresh can run without stealing a slot.
localparam DOT = 4;
reg  [15:0] seq_addr [0:3];
reg  [15:0] seq_exp  [0:3];

task vdc_stream;
    input integer dots;
    integer k, n;
    reg [15:0] prev_exp;
    reg        prev_rd;
    begin
        prev_rd = 1'b0;
        for (k = 0; k < dots; k = k + 1) begin
            @(negedge clk);
            vram_addr = seq_addr[k % 4];
            vram_rd   = (k % 4) != 3;
            clkref    = 1'b1;
            @(negedge clk);
            clkref    = 1'b0;
            @(negedge clk);
            if (prev_rd && vram_dout !== prev_exp) begin
                $display("FAIL VDC slot %0d (addr %h) = %h, expected %h",
                         k - 1, seq_addr[(k - 1) % 4], vram_dout, prev_exp);
                errors = errors + 1;
            end
            prev_rd  = (k % 4) != 3;
            prev_exp = seq_exp[k % 4];
            for (n = 3; n < DOT; n = n + 1)
                @(negedge clk);
        end
        vram_rd = 1'b0;
    end
endtask

// both VDCs read one word per dot, every dot, data checked one dot later
task vdc_dual;
    input integer dots;
    integer k;
    reg [15:0] e0, e1;
    reg        p;
    begin
        p = 1'b0;
        for (k = 0; k < dots; k = k + 1) begin
            @(negedge clk);
            vram_addr  = 16'h0200 + k;
            vram1_addr = 16'h0100 + k;
            vram_rd    = 1'b1;
            vram1_rd   = 1'b1;
            clkref     = 1'b1;
            @(negedge clk);
            clkref     = 1'b0;
            @(negedge clk);
            if (p && vram_dout !== e0) begin
                $display("FAIL VDC0 dual slot %0d = %h, expected %h", k - 1, vram_dout, e0);
                errors = errors + 1;
            end
            if (p && vram1_dout !== e1) begin
                $display("FAIL VDC1 dual slot %0d = %h, expected %h", k - 1, vram1_dout, e1);
                errors = errors + 1;
            end
            p  = 1'b1;
            e0 = 16'hB000 + k;
            e1 = 16'hA000 + k;
            repeat (DOT - 3) @(negedge clk);
        end
        vram_rd = 1'b0;
        vram1_rd = 1'b0;
    end
endtask

task vdc_write;
    input [15:0] a;
    input [15:0] din;
    begin
        @(negedge clk);
        vram_addr = a;
        vram_din  = din;
        vram_we   = 1'b1;
        clkref    = 1'b1;
        @(negedge clk);
        clkref    = 1'b0;
        repeat (DOT - 1) @(negedge clk);
        vram_we   = 1'b0;
    end
endtask
function [21:0] vram_word;     // VDC0 VRAM word a -> model word (bank 3, last 64 KiB)
    input [15:0] a;
    begin
        vram_word = 22'h3F8000 + {7'd0, a[14:0]};
    end
endfunction
function [21:0] vram1_word;    // VDC1 VRAM word a -> model word (bank 1, last 64 KiB)
    input [15:0] a;
    begin
        vram1_word = 22'h1F8000 + {7'd0, a[14:0]};
    end
endfunction

reg [7:0]  d;
reg [15:0] q;
integer    c;

initial begin
    fill_rom(8'h00);
    repeat (10) @(posedge clk);
    resetn = 1;
    wait (sdram_init_done);
    repeat (20) @(posedge clk);

    // ---- sequential code fetch --------------------------------------------
    total = 0;
    for (i = 0; i < 256; i = i + 1)
        check_read("sequential", 22'h001000 + i, 8'h00);
    $display("sequential: 256 bytes in %0d clk (%0d.%02d clk/byte, 2 = no wait)",
             total, total / 256, (total % 256) * 100 / 256);
    if (total > 256 * 4) begin
        $display("FAIL sequential: too many wait states");
        errors = errors + 1;
    end

    // ---- scattered reads, including lines that alias in the cache --------
    total = 0;
    for (i = 0; i < 200; i = i + 1)
        check_read("random", ($random & 22'h3fff), 8'h00);
    for (i = 0; i < 64; i = i + 1)
        check_read("alias", (i & 1) ? 22'h000020 + i[5:1] : 22'h002020 + i[5:1], 8'h00);

    // ---- reload: loader rewrites the ROM while ld_active is high ---------
    for (i = 0; i < 16; i = i + 1)
        check_read("pre-reload", 22'h000400 + i, 8'h00);
    // leave a demand fill in flight as ld_active rises
    @(negedge clk);
    rom_a  = 22'h000800;
    rom_rd = 1'b1;
    @(negedge clk);
    rom_rd = 1'b0;
    @(negedge clk);
    ld_active = 1'b1;
    for (i = 0; i < 16; i = i + 1)
        loader_write(23'h000400 + i, pattern(23'h000400 + i, 8'h5a));
    loader_write(23'h000800, pattern(23'h000800, 8'h5a));
    // the rest of the "new game" image appears behind the controller's back
    repeat (100) @(posedge clk);
    for (i = 0; i < 8192; i = i + 1)
        if (!(i >= 23'h000400 / 2 && i < 23'h000410 / 2) && i != 23'h000800 / 2)
            sd.mem[i] = {pattern(i * 2 + 1, 8'h5a), pattern(i * 2, 8'h5a)};
    @(negedge clk);
    ld_active = 1'b0;
    repeat (20) @(posedge clk);
    for (i = 0; i < 16; i = i + 1)
        check_read("post-reload", 22'h000400 + i, 8'h5a);
    check_read("post-reload in-flight", 22'h000800, 8'h5a);
    for (i = 0; i < 64; i = i + 1)
        check_read("post-reload seq", 22'h001000 + i, 8'h5a);

    // ---- VDC address bit 15 -------------------------------------------------
    // idle dots first: without clkref no refresh could run during the ROM
    // part, and the urgent backlog would steal the first slots
    for (i = 0; i < 400; i = i + 1) begin
        @(negedge clk);
        clkref = 1'b1;
        @(negedge clk);
        clkref = 1'b0;
        repeat (DOT - 2) @(negedge clk);
    end
    sd.mem[vram_word(16'h0040)] = 16'h1234;
    sd.mem[vram_word(16'h0041)] = 16'h5678;
    seq_addr[0] = 16'h8040; seq_exp[0] = 16'h0000;
    seq_addr[1] = 16'h0041; seq_exp[1] = 16'h5678;
    seq_addr[2] = 16'h8041; seq_exp[2] = 16'h0000;
    seq_addr[3] = 16'h0040; seq_exp[3] = 16'h1234; // idle dot
    vdc_stream(64);
    seq_addr[3] = 16'h0000;
    seq_addr[2] = 16'h0040; seq_exp[2] = 16'h1234;
    vdc_stream(64);
    vdc_write(16'h8040, 16'hdead);    repeat (40) @(posedge clk);
    if (sd.mem[vram_word(16'h0040)] !== 16'h1234) begin
        $display("FAIL bit15 write reached VRAM[0040] = %h",
                 sd.mem[vram_word(16'h0040)]);
        errors = errors + 1;
    end

    // ---- VDC1 (SuperGrafx) channel, interleaved with VDC0 ------------------
    // both VDCs run on the same dot: VDC1 gets cycle 1/3, VDC0 cycle 2/4
    for (i = 0; i < 64; i = i + 1) begin
        sd.mem[vram1_word(16'h0100 + i)] = 16'hA000 + i;
        sd.mem[vram_word(16'h0200 + i)]  = 16'hB000 + i;
    end
    vdc_dual(64);

    // ---- refresh actually ran and the model saw no AC violation -------------
    $display("SDRAM model: %0d ACT, %0d READ, %0d WRITE, %0d REFRESH, %0d AC errors",
             sd.n_act, sd.n_rd, sd.n_wr, sd.n_ref, sd.errors_model);
    if (sd.errors_model != 0) errors = errors + sd.errors_model;
    if (sd.n_ref == 0) begin
        $display("FAIL no refresh was issued");
        errors = errors + 1;
    end

    if (errors == 0)
        $display("\n*** tb_rom_cache16 PASSED ***");
    else
        $display("\n*** tb_rom_cache16 FAILED with %0d error(s) ***", errors);
    $finish;
end

initial begin
    #20_000_000;
    $display("FAIL timeout");
    $display("\n*** tb_rom_cache16 FAILED with timeout ***");
    $finish;
end

endmodule
