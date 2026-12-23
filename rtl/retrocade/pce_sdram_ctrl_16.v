// Papilio Retrocade: SDRAM scheduler for the PC Engine / SuperGrafx core.
//
// Top half (host port, HuCard ROM cache, VDC bridges with the bit-15 handling
// and the late-capture timing) is the one of rtl/tang/pce_sdram_ctrl_3ch.v from
// PCEGT_TangNano (itself built on SNESTang's Nano 20K controller, nand2mario).
// Bottom layer (pce_sdram_interleaved16) is re-done for the Retrocade's external
// 16-bit W9825G6KH (4 banks, 13 row bits, 9 column bits, 2 DQM). The 16-bit
// command timing and pin conventions follow Papilio-Retrocade/snescore
// (src/sdram_cl2_3ch.v, SNESTang's Primer 25K controller family).
//
// Removed against the Nano 20K controller: the PicoRV32 channel, CD RAM cache,
// ADPCM RAM (CD-ROM^2 is not part of this port). Channel 1 serves VDC1 only.
//
// The 8 MiB window is partitioned by physical SDRAM bank (unchanged):
//   banks 0-1: HuCard ROM and loader writes
//   VDC1 VRAM: last 64 KiB of bank 1 (SuperGrafx)
//   bank 3:    VDC0 VRAM (last 64 KiB, 0x7f0000-0x7fffff)
// Byte address -> bank = a[22:21], row = a[20:10] (zero extended to 13 bits),
// column = a[9:1] (16-bit word).
//
// One VRAM word is one 16-bit SDRAM word, so every VDC access is one access.
// A HuCard cache line (32 bits) is two READ commands to the open row: the first
// one keeps the row open (A10=0), the second one has auto-precharge.

module pce_sdram_ctrl_16 #(
    parameter FREQ = 86_400_000,
    parameter [1:0] VDC1_BANK = 2'd1
) (
    input  wire        clk,          // 43.2 MHz console clock
    input  wire        clk_mem,      // 86.4 MHz
    input  wire        clk_sdram,    // 86.4 MHz, phase shifted: the chip clock
    input  wire        clkref,
    input  wire        refresh_window,
    input  wire        resetn,

    output wire        O_sdram_clk,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    inout  wire [15:0] IO_sdram_dq,
    output wire [12:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    output wire [1:0]  O_sdram_dqm,

    input  wire        ld_wr,
    input  wire [22:0] ld_addr,
    input  wire [7:0]  ld_data,
    output wire        ld_busy,
    output wire        ld_idle,
    input  wire        ld_active,

    input  wire        rom_rd,
    input  wire [21:0] rom_a,
    input  wire [22:0] rom_offset,
    output wire [7:0]  rom_do,
    output wire        rom_rdy,

    input  wire [15:0] vram_addr,
    input  wire [15:0] vram_din,
    output wire [15:0] vram_dout,
    input  wire        vram_rd,
    input  wire        vram_we,

    input  wire [15:0] vram1_addr,
    input  wire [15:0] vram1_din,
    output wire [15:0] vram1_dout,
    input  wire        vram1_rd,
    input  wire        vram1_we,

    output reg         init_done
);

// -------------------------------------------------------------------------
// Host port: loader writes and cached HuCard reads
// -------------------------------------------------------------------------
wire init_done_mem;
reg [1:0] init_done_mem_sync;
always @(posedge clk) begin
    if (!resetn)
        init_done_mem_sync <= 2'b00;
    else
        init_done_mem_sync <= {init_done_mem_sync[0], init_done_mem};
end

// Console requests are registered first: the CPU address decode feeding them
// is too long to also reach the cache compare within one clk_sys cycle, and
// the CPU only samples WAIT_N five clocks after changing its address.
reg         rom_rd_q;
reg  [21:0] rom_a_q;
always @(posedge clk) begin
    rom_a_q <= rom_a;
    if (!resetn)
        rom_rd_q <= 1'b0;
    else
        rom_rd_q <= rom_rd;
end

wire [22:0] rom_addr_eff = {1'b0, rom_a_q} + rom_offset;

reg         host_req;
wire        host_ack;
reg  [22:0] host_addr;
reg  [15:0] host_din;
reg  [1:0]  host_ds;
reg         host_we;

reg [1:0] host_ack_sync;
reg       host_ack_seen;
wire      host_busy = host_req != host_ack_sync[1];

localparam HOST_NONE   = 2'd0;
localparam HOST_LOADER = 2'd1;
localparam HOST_ROM    = 2'd2;
reg [1:0] host_kind;

reg         wr_pending;
reg  [22:0] wr_addr;
reg  [7:0]  wr_data;

reg         rom_pending;
reg  [22:0] rom_addr_r;
reg  [7:0]  rom_do_r;

// HuCard read cache: ROM_LINES direct-mapped lines of 32 bits (two SDRAM
// words), plus a next-line prefetch issued on idle host slots, so straight-line
// code and table reads run almost wait-free.
localparam ROM_IDX_W = 3;
localparam ROM_LINES = 1 << ROM_IDX_W;
localparam ROM_TAG_W = 21 - ROM_IDX_W;
wire [31:0] host_dout32;
reg  [ROM_LINES-1:0] rc_valid;
reg  [ROM_TAG_W-1:0] rc_tag  [0:ROM_LINES-1];
reg  [31:0]          rc_data [0:ROM_LINES-1];

wire [20:0] rom_line     = rom_addr_eff[22:2];
wire [ROM_IDX_W-1:0] rom_idx = rom_line[ROM_IDX_W-1:0];
wire [31:0] rom_word     = rc_data[rom_idx];
wire cache_hit = rc_valid[rom_idx] && rc_tag[rom_idx] == rom_line[20:ROM_IDX_W];
wire [7:0] cache_byte    = rom_word >> {rom_addr_eff[1:0], 3'b000};

// pending demand read: the line may have been filled meanwhile (prefetch)
wire [20:0] pend_line    = rom_addr_r[22:2];
wire [ROM_IDX_W-1:0] pend_idx = pend_line[ROM_IDX_W-1:0];
wire [31:0] pend_word    = rc_data[pend_idx];
wire pend_hit = rc_valid[pend_idx] && rc_tag[pend_idx] == pend_line[20:ROM_IDX_W];

reg  [20:0] fill_line;    // line address of the read in flight
reg         fill_kill;    // a reload started while it was in flight
reg  [20:0] pf_line;      // next line to prefetch
reg         pf_want;
wire [ROM_IDX_W-1:0] pf_idx = pf_line[ROM_IDX_W-1:0];
wire pf_present = rc_valid[pf_idx] && rc_tag[pf_idx] == pf_line[20:ROM_IDX_W];

assign rom_do  = rom_do_r;
assign rom_rdy = ~rom_pending;
assign ld_busy = wr_pending;
assign ld_idle = !ld_wr && !wr_pending &&
                 !(host_busy && host_kind == HOST_LOADER);

always @(posedge clk) begin
    if (!resetn) begin
        host_req      <= 1'b0;
        host_ack_sync <= 2'b00;
        host_ack_seen <= 1'b0;
        host_addr     <= 23'd0;
        host_din      <= 16'd0;
        host_ds       <= 2'b00;
        host_we       <= 1'b0;
        host_kind     <= HOST_NONE;
        wr_pending    <= 1'b0;
        rom_pending   <= 1'b0;
        rom_addr_r    <= 23'h7fffff;
        rom_do_r      <= 8'hff;
        rc_valid      <= {ROM_LINES{1'b0}};
        fill_line     <= 21'd0;
        fill_kill     <= 1'b0;
        pf_line       <= 21'd0;
        pf_want       <= 1'b0;
        init_done     <= 1'b0;
    end else begin
        host_ack_sync <= {host_ack_sync[0], host_ack};
        init_done     <= init_done_mem_sync[1];

        if (ld_wr && !wr_pending) begin
            wr_pending <= 1'b1;
            wr_addr    <= ld_addr;
            wr_data    <= ld_data;
        end

        // A reload in progress invalidates everything the ROM read path
        // knows about. Clearing the cache alone is not enough: rom_addr_r
        // is only reset to its sentinel at power-on, so if the very first
        // address the CPU fetches after the reloaded game's reset happens to
        // equal the last address read by the *previous* game (very likely
        // for bank-switched HuCards such as SF2, whose reset/IRQ vectors sit
        // at bank-relative addresses that can coincide across loads), the
        // `rom_addr_r != rom_addr_eff` guard below stays false and the CPU
        // silently gets served the stale `rom_do_r` byte instead of ever
        // issuing a fresh SDRAM read. Forcing rom_addr_r back to its
        // impossible sentinel (and dropping any pending request left over
        // from the previous game) guarantees the first post-reload access
        // always misses and re-fetches. A read in flight during the reload
        // never becomes a valid line (fill_kill).
        if (ld_active) begin
            rc_valid    <= {ROM_LINES{1'b0}};
            rom_addr_r  <= 23'h7fffff;
            rom_pending <= 1'b0;
            pf_want     <= 1'b0;
            fill_kill   <= 1'b1;
        end

        if (rom_rd_q && !rom_pending && rom_addr_r != rom_addr_eff) begin
            rom_addr_r <= rom_addr_eff;
            if (cache_hit)
                rom_do_r <= cache_byte;
            else
                rom_pending <= 1'b1;
            if (!ld_active) begin
                pf_line <= rom_line + 21'd1;
                pf_want <= 1'b1;
            end
        end else if (rom_pending && pend_hit) begin
            // filled meanwhile by a prefetch
            rom_do_r    <= pend_word >> {rom_addr_r[1:0], 3'b000};
            rom_pending <= 1'b0;
        end else if (pf_want && pf_present) begin
            pf_want <= 1'b0;
        end

        if (host_ack_sync[1] != host_ack_seen) begin
            host_ack_seen <= host_ack_sync[1];
            if (host_kind == HOST_ROM) begin
                if (!fill_kill && !ld_active)
                    rc_valid[fill_line[ROM_IDX_W-1:0]] <= 1'b1;
                if (rom_pending && pend_line == fill_line && !fill_kill) begin
                    rom_do_r    <= host_dout32 >> {rom_addr_r[1:0], 3'b000};
                    rom_pending <= 1'b0;
                end
            end
            host_kind <= HOST_NONE;
        end

        if (init_done && !host_busy) begin
            if (wr_pending) begin
                host_addr  <= wr_addr;
                host_din   <= {wr_data, wr_data};
                host_ds    <= wr_addr[0] ? 2'b10 : 2'b01;
                host_we    <= 1'b1;
                host_kind  <= HOST_LOADER;
                host_req   <= ~host_req;
                wr_pending <= 1'b0;
            end else if (host_kind == HOST_NONE &&
                         ((rom_pending && !pend_hit) ||
                          (pf_want && !pf_present && !ld_active))) begin
                // demand miss first, otherwise prefetch the next line
                if (rom_pending && !pend_hit) begin
                    fill_line <= pend_line;
                    host_addr <= {pend_line, 2'b00};
                    rc_valid[pend_idx] <= 1'b0;
                end else begin
                    fill_line <= pf_line;
                    host_addr <= {pf_line, 2'b00};
                    rc_valid[pf_idx] <= 1'b0;
                    pf_want   <= 1'b0;
                end
                fill_kill <= ld_active;
                host_din  <= 16'd0;
                host_ds   <= 2'b11;
                host_we   <= 1'b0;
                host_kind <= HOST_ROM;
                host_req  <= ~host_req;
            end
        end
    end
end
// line storage (no reset: guarded by rc_valid)
always @(posedge clk) begin
    if (host_ack_sync[1] != host_ack_seen && host_kind == HOST_ROM) begin
        rc_tag[fill_line[ROM_IDX_W-1:0]]  <= fill_line[20:ROM_IDX_W];
        rc_data[fill_line[ROM_IDX_W-1:0]] <= host_dout32;
    end
end

// -------------------------------------------------------------------------
// VDC0 bridge. The VDC changes its memory slot on clkref; the request remains
// stable until the bank-3 slot accepts it. Address bit 15 is outside the
// physical 32K-word VRAM and reads as zero: such reads are still issued (as a
// read of addr[14:0]) with a zero flag that travels with the request, so the
// zero lands exactly in the slot that asked for it. Masking the output with
// the *current* VDC address instead zeroed (or failed to zero) the data of
// the neighbouring slot, since the VDC captures after it has moved on.
// -------------------------------------------------------------------------
reg         vram_req;
wire        vram_ack;
reg  [14:0] vram_addr_r;
reg  [15:0] vram_din_r;
reg         vram_we_r;
reg         vram_zero_r;
wire [15:0] vram_dout_mem;
reg  [15:0] vram_addr_seen;
reg         vram_rd_d;
reg         vram_we_d;

assign vram_dout = vram_dout_mem;

// The bridges run in the clk_sys domain (same clock as the VDC): the raw VDC
// outputs (RAM_A/RD/WE go through the BG address adders and slot decode) need
// a full 23 ns clk_sys period to settle; sampling them with clk_mem gave only
// 11.57 ns and failed timing by up to 10 ns (see timing report), producing
// wrong addresses and glitched SDRAM commands. The registered request is then
// seen by the clk_mem controller on the next clk_mem edge.
always @(posedge clk) begin
    if (!resetn) begin
        vram_req       <= 1'b0;
        vram_addr_r    <= 15'd0;
        vram_din_r     <= 16'd0;
        vram_we_r      <= 1'b0;
        vram_zero_r    <= 1'b0;
        vram_addr_seen <= 16'hffff;
        vram_rd_d      <= 1'b0;
        vram_we_d      <= 1'b0;
    end else begin
        vram_rd_d <= vram_rd;
        vram_we_d <= vram_we;

        if (!(vram_we && vram_addr[15]) &&
            ((vram_we && (!vram_we_d || vram_addr != vram_addr_seen)) ||
             (vram_rd && (!vram_rd_d || vram_addr != vram_addr_seen)))) begin
            vram_addr_r    <= vram_addr[14:0];
            vram_din_r     <= vram_din;
            vram_we_r      <= vram_we;
            vram_zero_r    <= vram_addr[15];
            vram_addr_seen <= vram_addr;
            vram_req       <= ~vram_req;
        end
    end
end

reg         vram1_req;
wire        vram1_ack;
reg  [14:0] vram1_addr_r;
reg  [15:0] vram1_din_r;
reg         vram1_we_r;
reg         vram1_zero_r;
wire [15:0] vram1_dout_mem;
reg  [15:0] vram1_addr_seen;
reg         vram1_rd_d;
reg         vram1_we_d;

assign vram1_dout = vram1_dout_mem;

always @(posedge clk) begin
    if (!resetn) begin
        vram1_req       <= 1'b0;
        vram1_addr_r    <= 15'd0;
        vram1_din_r     <= 16'd0;
        vram1_we_r      <= 1'b0;
        vram1_zero_r    <= 1'b0;
        vram1_addr_seen <= 16'hffff;
        vram1_rd_d      <= 1'b0;
        vram1_we_d      <= 1'b0;
    end else begin
        vram1_rd_d <= vram1_rd;
        vram1_we_d <= vram1_we;

        if (!(vram1_we && vram1_addr[15]) &&
            ((vram1_we && (!vram1_we_d || vram1_addr != vram1_addr_seen)) ||
             (vram1_rd && (!vram1_rd_d || vram1_addr != vram1_addr_seen)))) begin
            vram1_addr_r    <= vram1_addr[14:0];
            vram1_din_r     <= vram1_din;
            vram1_we_r      <= vram1_we;
            vram1_zero_r    <= vram1_addr[15];
            vram1_addr_seen <= vram1_addr;
            vram1_req       <= ~vram1_req;
        end
    end
end

pce_sdram_interleaved16 #(
    .FREQ(FREQ),
    .VDC1_BANK(VDC1_BANK)
) memory (
    .SDRAM_DQ(IO_sdram_dq),
    .SDRAM_A(O_sdram_addr),
    .SDRAM_DQM(O_sdram_dqm),
    .SDRAM_BA(O_sdram_ba),
    .SDRAM_nCS(O_sdram_cs_n),
    .SDRAM_nWE(O_sdram_wen_n),
    .SDRAM_nRAS(O_sdram_ras_n),
    .SDRAM_nCAS(O_sdram_cas_n),
    .SDRAM_CLK(O_sdram_clk),
    .clk(clk_mem),
    .clk_sdram(clk_sdram),
    .clkref(clkref),
    .refresh_window(refresh_window),
    .resetn(resetn),
    .host_addr(host_addr),
    .host_din(host_din),
    .host_ds(host_ds),
    .host_dout32(host_dout32),
    .host_req(host_req),
    .host_ack(host_ack),
    .host_we(host_we),
    .vram_addr(vram_addr_r),
    .vram_din(vram_din_r),
    .vram_dout(vram_dout_mem),
    .vram_req(vram_req),
    .vram_ack(vram_ack),
    .vram_we(vram_we_r),
    .vram_zero(vram_zero_r),
    .vram1_addr(vram1_addr_r),
    .vram1_din(vram1_din_r),
    .vram1_dout(vram1_dout_mem),
    .vram1_req(vram1_req),
    .vram1_ack(vram1_ack),
    .vram1_we(vram1_we_r),
    .vram1_zero(vram1_zero_r),
    .init_done(init_done_mem)
);

endmodule


// 16-bit SDRAM layer. Fixed eight-cycle schedule at 86.4 MHz, re-synchronised
// to the dot clock (clkref) exactly as in the 32-bit version:
//
//   cycle 1: VDC1 ACT (or refresh)      cycle 3: VDC1 READ/WRITE
//   cycle 2: VDC0 ACT, host write       cycle 4: VDC0 READ/WRITE
//   cycle 5: host READ #1 (row open)    next clock: host READ #2 (auto-precharge)
//   cycle 7: host ACT
//
// Reads are captured three clocks after their command (CAS latency 2 plus the
// input register), counted from the command, so a clkref re-sync in between
// cannot move the capture point.
module pce_sdram_interleaved16 #(
    parameter FREQ = 86_400_000,
    parameter [1:0] VDC1_BANK = 2'd1
) (
    inout  wire [15:0] SDRAM_DQ,
    output wire [12:0] SDRAM_A,
    output reg  [1:0]  SDRAM_DQM,
    output reg  [1:0]  SDRAM_BA,
    output wire        SDRAM_nCS,
    output wire        SDRAM_nWE,
    output wire        SDRAM_nRAS,
    output wire        SDRAM_nCAS,
    output wire        SDRAM_CLK,
    input  wire        clk,
    input  wire        clk_sdram,
    input  wire        clkref,
    input  wire        refresh_window,
    input  wire        resetn,

    input  wire [22:0] host_addr,
    input  wire [15:0] host_din,
    input  wire [1:0]  host_ds,
    output reg  [31:0] host_dout32,
    input  wire        host_req,
    output reg         host_ack,
    input  wire        host_we,

    input  wire [14:0] vram_addr,
    input  wire [15:0] vram_din,
    output reg  [15:0] vram_dout,
    input  wire        vram_req,
    output reg         vram_ack,
    input  wire        vram_we,
    input  wire        vram_zero,

    input  wire [14:0] vram1_addr,
    input  wire [15:0] vram1_din,
    output reg  [15:0] vram1_dout,
    input  wire        vram1_req,
    output reg         vram1_ack,
    input  wire        vram1_we,
    input  wire        vram1_zero,
    output reg         init_done
);

localparam CMD_NOP          = 4'b1111;
localparam CMD_SET_MODE     = 4'b0000;
localparam CMD_ACTIVATE     = 4'b0011;
localparam CMD_WRITE        = 4'b0100;
localparam CMD_READ         = 4'b0101;
localparam CMD_REFRESH      = 4'b0001;
localparam CMD_PRECHARGE    = 4'b0010;
// burst length 1, sequential, CAS latency 2, burst write
localparam [12:0] MODE_REG  = {6'b000000, 3'd2, 1'b0, 3'b000};
localparam integer CFG_DELAY = FREQ / 5000;   // 200 us power-up wait

reg [3:0]  cmd;
reg [12:0] addr_out;
reg        dq_oen;
reg [15:0] dq_out;
wire [15:0] dq_in = SDRAM_DQ;

assign SDRAM_DQ = dq_oen ? 16'bz : dq_out;
assign SDRAM_A = addr_out;
assign {SDRAM_nCS, SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} = cmd;
assign SDRAM_CLK = clk_sdram;

reg [$clog2(CFG_DELAY)-1:0] cfg_delay;
reg [4:0] init_cycle;
reg       configuring;
reg [2:0] cycle;
reg       clkref_r;

reg        refresh_block;
reg [3:0]  refresh_hold;   // clk_mem edges the bus stays blocked after a refresh
reg        slot_first;     // first pass of a dot slot: only here may an ACT be issued
reg [15:0] refresh_cnt;
reg [3:0]  refresh_due;
wire       need_refresh = (refresh_due != 4'd0);
reg [1:0]  rw_sync = 2'b00; // refresh_window (core in reset) into clk_mem
wire       in_reset_window = rw_sync[1];

// Distributed, on-demand refresh (SNESTang model): single refresh commands
// spread across the whole frame, one only when the bus is genuinely idle.
// 64 ms / 8192 rows -> one every ~7.8 us.
reg [22:0] addr_latch [0:2];
reg [15:0] din_latch  [0:2];
reg        vram_zero_latch;
reg        vram1_zero_latch;
reg [1:0]  ds_latch   [0:2];
reg [2:0]  oe_latch;
reg [2:0]  we_latch;
reg [2:0]  active;
reg        host_cas1_done;
reg        host_cas2_done;
reg [1:0]  host_cap1;       // countdown to capturing the first host word
reg [1:0]  host_cap2;       // ... and the second
reg [15:0] host_w0;
reg [1:0]  vdc1_capture_delay;
reg [1:0]  vram_capture_delay;

localparam integer RFRSH_CYCLES = FREQ / 128_000;
wire       vram_pending  = (vram_req  != vram_ack);
wire       vram1_pending = (vram1_req != vram1_ack);
wire       refresh_vram_idle = !vram_pending && !vram1_pending;
// An urgent refresh would steal a dot from the VDC (visible as sprite/tile
// glitches), so SuperGrafx never takes one; vram_pending is the exact question:
// a request is queued for this dot or it is not.
wire       refresh_allowed = in_reset_window || refresh_vram_idle;
always @(posedge clk)
    rw_sync <= {rw_sync[0], refresh_window};
wire       refresh_now   = need_refresh && !refresh_block && slot_first &&
                           !active[0] && !active[1] && !active[2] &&
                           refresh_allowed;

always @(posedge clk) begin
    if (!resetn) begin
        cmd           <= CMD_NOP;
        addr_out      <= 13'd0;
        SDRAM_DQM     <= 2'b11;
        SDRAM_BA      <= 2'b00;
        dq_oen        <= 1'b1;
        dq_out        <= 16'd0;
        cfg_delay     <= 0;
        init_cycle    <= 0;
        configuring   <= 1'b0;
        init_done     <= 1'b0;
        cycle         <= 3'd0;
        clkref_r      <= 1'b0;
        refresh_block <= 1'b0;
        refresh_hold  <= 4'd0;
        slot_first    <= 1'b0;
        refresh_cnt   <= 16'd0;
        refresh_due   <= 4'd0;
        host_ack      <= 1'b0;
        vram_ack      <= 1'b0;
        vram1_ack     <= 1'b0;
        host_dout32   <= 32'd0;
        vram_dout     <= 16'd0;
        vram1_dout    <= 16'd0;
        oe_latch      <= 3'b000;
        we_latch      <= 3'b000;
        active        <= 3'b000;
        host_cas1_done <= 1'b0;
        host_cas2_done <= 1'b0;
        host_cap1     <= 2'd0;
        host_cap2     <= 2'd0;
        host_w0       <= 16'd0;
        vdc1_capture_delay <= 2'd0;
        vram_capture_delay <= 2'd0;
    end else begin
        cmd       <= CMD_NOP;
        SDRAM_DQM <= 2'b11;
        dq_oen    <= 1'b1;
        clkref_r  <= clkref;

        if (!init_done && !configuring) begin
            if (cfg_delay == CFG_DELAY-1) begin
                configuring <= 1'b1;
                init_cycle  <= 0;
            end else begin
                cfg_delay <= cfg_delay + 1'b1;
            end
        end else if (configuring) begin
            init_cycle <= init_cycle + 1'b1;
            case (init_cycle)
                0: begin
                    cmd <= CMD_PRECHARGE;
                    addr_out[10] <= 1'b1;
                    SDRAM_BA <= 2'b00;
                end
                2:  cmd <= CMD_REFRESH;
                8:  cmd <= CMD_REFRESH;
                14: begin
                    cmd <= CMD_SET_MODE;
                    addr_out <= MODE_REG;
                    SDRAM_BA <= 2'b00;
                end
                16: begin
                    configuring <= 1'b0;
                    init_done   <= 1'b1;
                    cycle       <= 3'd0;
                end
                default: ;
            endcase
        end else if (init_done) begin
            // Phase. The VDC drives its memory address right after the clkref
            // edge U; the clk_sys bridge registers the request at U+2 and the
            // controller sees it from U+3. Loading 6 puts cycle 1 (VDC1 ACT) at
            // U+3 and cycle 2 (VDC0 ACT) at U+4, so both reads complete inside
            // the same dot for dot periods of 12 and 16 clk_mem edges (7.16 and
            // 5.37 MHz). The HuC6260 only ever lengthens a dot (once per line).
            if (clkref && !clkref_r)
                cycle <= 3'd6;
            else
                cycle <= cycle + 3'd1;

            // First pass of a dot slot (until cycle 4): the only window where an
            // ACT may start, so its CAS and capture always complete before the
            // next resync. Refresh is also only decided here.
            if (cycle == 3'd4)
                slot_first <= 1'b0;
            if (clkref && !clkref_r)
                slot_first <= 1'b1;

            // Bus blocked for 8 clk_mem edges after a refresh command (tRFC).
            if (refresh_hold != 4'd0) begin
                refresh_hold <= refresh_hold - 4'd1;
                if (refresh_hold == 4'd1)
                    refresh_block <= 1'b0;
            end

            if (refresh_cnt == RFRSH_CYCLES - 1)
                refresh_cnt <= 16'd0;
            else
                refresh_cnt <= refresh_cnt + 16'd1;

            if (refresh_cnt == RFRSH_CYCLES - 1) begin
                if (!(cycle == 3'd1 && refresh_now) && refresh_due != 4'd15)
                    refresh_due <= refresh_due + 4'd1;
            end else if (cycle == 3'd1 && refresh_now)
                refresh_due <= refresh_due - 4'd1;

            // Host write completion (CAS at cycle 2, done at cycle 0).
            if (cycle == 3'd0 && active[0] && host_cas1_done && we_latch[0]) begin
                host_ack       <= host_req;
                active[0]      <= 1'b0;
                host_cas1_done <= 1'b0;
            end

            // Refresh replaces the channel-1 ACT of an idle first pass.
            if (cycle == 3'd1 && refresh_now) begin
                cmd           <= CMD_REFRESH;
                refresh_block <= 1'b1;
                refresh_hold  <= 4'd8;
            end

            // Channel 1 (VDC1 only): ACT at cycle 1.
            if (cycle == 3'd1 && !refresh_block && !refresh_now && !active[1]) begin
                if (vram1_req != vram1_ack && slot_first &&
                    !(active[0] && addr_latch[0][22:21] == VDC1_BANK)) begin
                    active[1]       <= 1'b1;
                    addr_latch[1]   <= {VDC1_BANK, 5'b11111, vram1_addr, 1'b0};
                    din_latch[1]    <= vram1_din;
                    vram1_zero_latch <= vram1_zero;
                    ds_latch[1]     <= 2'b11;
                    we_latch[1]     <= vram1_we;
                    oe_latch[1]     <= !vram1_we;
                    addr_out        <= {2'b00, 5'b11111, vram1_addr[14:9]};
                    SDRAM_BA        <= VDC1_BANK;
                    cmd             <= CMD_ACTIVATE;
                end else begin
                    active[1]     <= 1'b0;
                    we_latch[1]   <= 1'b0;
                    oe_latch[1]   <= 1'b0;
                end
            end

            // VDC0 ACT at cycle 2.
            if (cycle == 3'd2 && !refresh_block &&
                !(active[0] && addr_latch[0][22:21] == 2'b11) && !active[2]) begin
                active[2] <= (vram_req != vram_ack) && slot_first;
                if (vram_req != vram_ack && slot_first) begin
                    addr_latch[2] <= {7'b1111111, vram_addr, 1'b0};
                    din_latch[2]  <= vram_din;
                    vram_zero_latch <= vram_zero;
                    ds_latch[2]   <= 2'b11;
                    we_latch[2]   <= vram_we;
                    oe_latch[2]   <= !vram_we;
                    addr_out      <= {2'b00, 5'b11111, vram_addr[14:9]};
                    SDRAM_BA      <= 2'b11;
                    cmd           <= CMD_ACTIVATE;
                end else begin
                    active[2]   <= 1'b0;
                    we_latch[2] <= 1'b0;
                    oe_latch[2] <= 1'b0;
                end

                // host write CAS, when this slot does not start a VDC0 ACT
                if (active[0] && we_latch[0] && !host_cas1_done &&
                    vram_req == vram_ack) begin
                    host_cas1_done <= 1'b1;
                    cmd            <= CMD_WRITE;
                    addr_out       <= {4'b0010, addr_latch[0][9:1]};
                    SDRAM_BA       <= addr_latch[0][22:21];
                    dq_oen         <= 1'b0;
                    dq_out         <= din_latch[0];
                    SDRAM_DQM      <= ~ds_latch[0];
                end
            end

            // Host write into bank 3: VDC0 owns the bank, so the write goes
            // out at cycle 2 even though no VDC0 ACT may start there.
            if (cycle == 3'd2 && !refresh_block && active[0] &&
                addr_latch[0][22:21] == 2'b11 && we_latch[0] && !host_cas1_done) begin
                host_cas1_done <= 1'b1;
                cmd            <= CMD_WRITE;
                addr_out       <= {4'b0010, addr_latch[0][9:1]};
                SDRAM_BA       <= 2'b11;
                dq_oen         <= 1'b0;
                dq_out         <= din_latch[0];
                SDRAM_DQM      <= ~ds_latch[0];
            end

            // VDC1 CAS at cycle 3 (auto-precharge).
            if (cycle == 3'd3 && active[1] && vdc1_capture_delay == 2'd0) begin
                vdc1_capture_delay <= 2'd3;
                vram1_ack <= vram1_req;
                cmd       <= we_latch[1] ? CMD_WRITE : CMD_READ;
                addr_out  <= {4'b0010, addr_latch[1][9:1]};
                SDRAM_BA  <= addr_latch[1][22:21];
                SDRAM_DQM <= 2'b00;
                if (we_latch[1]) begin
                    dq_oen <= 1'b0;
                    dq_out <= din_latch[1];
                end
            end

            // VDC0 CAS at cycle 4 (auto-precharge).
            if (cycle == 3'd4 && active[2] && vram_capture_delay == 2'd0) begin
                vram_capture_delay <= 2'd3;
                vram_ack  <= vram_req;
                cmd       <= we_latch[2] ? CMD_WRITE : CMD_READ;
                addr_out  <= {4'b0010, addr_latch[2][9:1]};
                SDRAM_BA  <= 2'b11;
                SDRAM_DQM <= 2'b00;
                if (we_latch[2]) begin
                    dq_oen <= 1'b0;
                    dq_out <= din_latch[2];
                end
            end

            // Host read, first word at cycle 5: the row stays open (A10 = 0).
            if (cycle == 3'd5 && active[0] && !we_latch[0] && !host_cas1_done) begin
                host_cas1_done <= 1'b1;
                host_cap1      <= 2'd3;
                cmd            <= CMD_READ;
                addr_out       <= {4'b0000, addr_latch[0][9:1]};
                SDRAM_BA       <= addr_latch[0][22:21];
                SDRAM_DQM      <= 2'b00;
            end
            // second word on the very next clock (the schedule has no command
            // there), next column of the open row, with auto-precharge.
            if (host_cas1_done && !host_cas2_done && active[0] && !we_latch[0] &&
                host_cap1 == 2'd3) begin
                host_cas2_done <= 1'b1;
                host_cap2      <= 2'd3;
                cmd            <= CMD_READ;
                addr_out       <= {4'b0010, addr_latch[0][9:2], 1'b1};
                SDRAM_BA       <= addr_latch[0][22:21];
                SDRAM_DQM      <= 2'b00;
            end

            if (vdc1_capture_delay != 0)
                vdc1_capture_delay <= vdc1_capture_delay - 2'd1;
            if (vram_capture_delay != 0)
                vram_capture_delay <= vram_capture_delay - 2'd1;
            if (host_cap1 != 0)
                host_cap1 <= host_cap1 - 2'd1;
            if (host_cap2 != 0)
                host_cap2 <= host_cap2 - 2'd1;

            // VDC1 capture, three clocks after CAS (even across a dot resync).
            if (active[1] && vdc1_capture_delay == 2'd1) begin
                if (oe_latch[1])
                    vram1_dout <= vram1_zero_latch ? 16'd0 : dq_in;
                else
                    vram1_dout <= din_latch[1];
                active[1] <= 1'b0;
            end

            // VDC0 capture.
            if (active[2] && vram_capture_delay == 2'd1) begin
                if (oe_latch[2])
                    vram_dout <= vram_zero_latch ? 16'd0 : dq_in;
                else
                    vram_dout <= din_latch[2];
                active[2] <= 1'b0;
            end

            // Host read capture: word 0 three clocks after READ #1, word 1 (and
            // the acknowledge) three clocks after READ #2.
            if (host_cap1 == 2'd1)
                host_w0 <= dq_in;
            if (host_cap2 == 2'd1) begin
                host_dout32    <= {dq_in, host_w0};
                host_ack       <= host_req;
                active[0]      <= 1'b0;
                host_cas1_done <= 1'b0;
                host_cas2_done <= 1'b0;
            end

            // Next host RAS at cycle 7.
            if (cycle == 3'd7 && !refresh_block && !active[0] &&
                !(active[1] && addr_latch[1][22:21] == host_addr[22:21]) &&
                !(active[2] && host_addr[22:21] == 2'b11) &&
                host_req != host_ack) begin
                active[0]      <= 1'b1;
                addr_latch[0]  <= host_addr;
                din_latch[0]   <= host_din;
                ds_latch[0]    <= host_ds;
                we_latch[0]    <= host_we;
                oe_latch[0]    <= !host_we;
                host_cas1_done <= 1'b0;
                host_cas2_done <= 1'b0;
                addr_out       <= {2'b00, host_addr[20:10]};
                SDRAM_BA       <= host_addr[22:21];
                cmd            <= CMD_ACTIVATE;
            end
        end
    end
end

endmodule
