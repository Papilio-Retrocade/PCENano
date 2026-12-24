//
// sega8_sdram16.v - single-channel 16-bit SDRAM controller for the Sega 8-bit core on the
// Papilio Retrocade (W9825G6KH, 13 row bits, 9 column bits, 16 data bits, CS on L14, no CKE).
//
// Written for this port (not derived from nand2mario's sdram.v). One client at a time:
//
//   * ROM loader: single byte writes (ld_wr strobe, ld_addr, ld_data), byte lane chosen by
//     ld_addr[0] through DQM. Highest priority after refresh.
//   * cartridge reads: level request rom_rd/rom_a. The controller keeps the last 16-bit word
//     it fetched, so two sequential byte reads cost one SDRAM access. rom_rdy/rom_do are
//     combinational from rom_a and the cache; a miss starts an access and rom_rdy rises
//     when the word is in the cache.
//   * auto refresh every REFRESH_INTERVAL clocks (192 at 26.87 MHz = 7.1 us, limit 7.8 us).
//
// Only bank 0 is used: the 4 MiB ROM window is 2 Mi words = 12 row bits x 9 column bits.
// Every access is ACTIVATE, READ/WRITE with auto-precharge, so all banks are idle between
// accesses and a refresh can follow any of them.
//
// Clock: `clk` is the 26.87 MHz master clock. The chip clock (O_sdram_clk in the top level)
// is `~clk` (180 degrees) or a phase shifted copy. READ command on edge E1, CAS latency 2:
// the data is valid at about E3 + 0.65 T and is captured in dq_in on E4, copied into the
// cache on E5.
//
// Timeline (edges counted from the one that loads the ACTIVATE command):
//   read    E0 ACT   E1 READ+AP   E4 dq_in   E5 cache   -> idle at E5
//   write   E0 ACT   E1 WRITE+AP (data, DQM)             -> idle at E4
//   refresh E0 REF                                       -> idle at E2
//
module sega8_sdram16 #(
    parameter REFRESH_INTERVAL = 192,
    parameter INIT_CLOCKS      = 6000,       // 200 us at 26.87 MHz is 5374
    // 0: the chip clock is clk inverted (180 degrees, the default). 1: the chip clock is clk
    // itself (0 degrees): the chip sees every command one clock later, so the read data is
    // captured one clock later.
    parameter CHIP_CLK_0DEG    = 0
) (
    input  wire        clk,
    input  wire        resetn,

    // SDRAM pins (the chip clock is generated in the top level)
    output wire        O_sdram_cs_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_wen_n,
    inout  wire [15:0] IO_sdram_dq,
    output wire [12:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    output wire [1:0]  O_sdram_dqm,

    // ROM loader byte write port
    input  wire        ld_wr,        // single cycle strobe
    input  wire [22:0] ld_addr,
    input  wire [7:0]  ld_data,
    output wire        ld_busy,      // a write is waiting (do not strobe again)
    output wire        ld_idle,      // nothing waiting and nothing in flight
    input  wire        ld_active,    // high while an image is being loaded

    // cartridge read port
    input  wire        rom_rd,
    input  wire [21:0] rom_a,
    output wire [7:0]  rom_do,
    output wire        rom_rdy,

    output reg         init_done
);

// CS# RAS# CAS# WE#
localparam [3:0] CMD_NOP  = 4'b0111;
localparam [3:0] CMD_ACT  = 4'b0011;
localparam [3:0] CMD_READ = 4'b0101;
localparam [3:0] CMD_WRITE= 4'b0100;
localparam [3:0] CMD_PRE  = 4'b0010;
localparam [3:0] CMD_REF  = 4'b0001;
localparam [3:0] CMD_MRS  = 4'b0000;

// mode register: burst length 1, sequential, CAS latency 2, burst write disabled -> single writes
localparam [12:0] MODE = 13'b000_0_00_010_0_000;

reg [3:0]  cmd;
reg [12:0] a;
reg [1:0]  dqm;
reg [15:0] dq_out;
reg        dq_oe;
reg [15:0] dq_in;

assign {O_sdram_cs_n, O_sdram_ras_n, O_sdram_cas_n, O_sdram_wen_n} = cmd;
assign O_sdram_addr = a;
assign O_sdram_ba   = 2'b00;
assign O_sdram_dqm  = dqm;
assign IO_sdram_dq  = dq_oe ? dq_out : 16'hzzzz;

always @(posedge clk) dq_in <= IO_sdram_dq;

localparam [2:0] S_INIT = 3'd0, S_IDLE = 3'd1, S_RD = 3'd2, S_WR = 3'd3, S_REF = 3'd4;
reg [2:0]  state;
reg [2:0]  t;
reg [13:0] init_t;
reg [8:0]  ref_cnt;

// loader write waiting
reg        wr_pend;
reg [22:0] wr_addr;
reg [7:0]  wr_data;
assign ld_busy = wr_pend;
assign ld_idle = !wr_pend && state == S_IDLE && init_done;

// read cache
reg        c_valid;
reg [20:0] c_word;
reg [15:0] c_data;
reg [20:0] rd_word;       // word being fetched

wire [20:0] want = rom_a[21:1];
wire        hit  = c_valid && c_word == want;
assign rom_rdy = !rom_rd || hit;
assign rom_do  = rom_a[0] ? c_data[15:8] : c_data[7:0];

wire ref_due = ref_cnt >= REFRESH_INTERVAL - 1;
wire rd_miss = rom_rd && !hit && !ld_active;

always @(posedge clk) begin
    cmd <= CMD_NOP;
    dqm <= 2'b00;
    dq_oe <= 1'b0;

    if (ld_wr && !wr_pend) begin
        wr_pend <= 1'b1;
        wr_addr <= ld_addr;
        wr_data <= ld_data;
    end
    if (ld_active) c_valid <= 1'b0;
    if (ref_cnt < 9'd511) ref_cnt <= ref_cnt + 9'd1;

    if (!resetn) begin
        state     <= S_INIT;
        init_t    <= 14'd0;
        init_done <= 1'b0;
        wr_pend   <= 1'b0;
        c_valid   <= 1'b0;
        ref_cnt   <= 9'd0;
        t         <= 3'd0;
    end else case (state)
    S_INIT: begin
        init_t <= init_t + 14'd1;
        if (init_t == INIT_CLOCKS)      begin cmd <= CMD_PRE; a <= 13'h0400; end
        if (init_t == INIT_CLOCKS + 4)  cmd <= CMD_REF;
        if (init_t == INIT_CLOCKS + 8)  cmd <= CMD_REF;
        if (init_t == INIT_CLOCKS + 12) begin cmd <= CMD_MRS; a <= MODE; end
        if (init_t == INIT_CLOCKS + 16) begin
            init_done <= 1'b1;
            ref_cnt   <= 9'd0;
            state     <= S_IDLE;
        end
    end

    S_IDLE: begin
        if (ref_due) begin
            cmd     <= CMD_REF;
            ref_cnt <= 9'd0;
            t       <= 3'd1;
            state   <= S_REF;
        end else if (wr_pend) begin
            cmd     <= CMD_ACT;
            a       <= {1'b0, wr_addr[21:10]};     // row = word address bits 20:9
            c_valid <= 1'b0;
            t       <= 3'd1;
            state   <= S_WR;
        end else if (rd_miss) begin
            cmd     <= CMD_ACT;
            a       <= {1'b0, want[20:9]};
            rd_word <= want;
            t       <= 3'd1;
            state   <= S_RD;
        end
    end

    S_RD: begin
        t <= t + 3'd1;
        if (t == 3'd1) begin
            cmd <= CMD_READ;
            a   <= {2'b00, 1'b1, 1'b0, rd_word[8:0]};   // A10 = auto precharge, column in A8:0
        end
        if (t == (CHIP_CLK_0DEG ? 3'd6 : 3'd5)) begin
            c_data  <= dq_in;
            c_word  <= rd_word;
            c_valid <= !ld_active;
            state   <= S_IDLE;
        end
    end

    S_WR: begin
        t <= t + 3'd1;
        if (t == 3'd1) begin
            cmd      <= CMD_WRITE;
            a        <= {2'b00, 1'b1, 1'b0, wr_addr[9:1]};
            dq_out   <= {wr_data, wr_data};
            dq_oe    <= 1'b1;
            dqm      <= wr_addr[0] ? 2'b01 : 2'b10;      // 1 = masked: bit 0 -> low byte
            wr_pend  <= 1'b0;
        end
        if (t == (CHIP_CLK_0DEG ? 3'd5 : 3'd4)) state <= S_IDLE;
    end

    S_REF: begin
        t <= t + 3'd1;
        if (t == (CHIP_CLK_0DEG ? 3'd3 : 3'd2)) state <= S_IDLE;
    end

    default: state <= S_IDLE;
    endcase
end

endmodule
