//
// Behavioural model of the Retrocade's external 16-bit SDRAM (W9825G6KH class:
// 4 banks, 13 row bits, 9 column bits, 2 DQM), burst length 1, CAS latency 2.
//
// Only the 8 MiB window the PC Engine core uses is stored: rows 0..2047 of each
// bank. Commands are latched on the falling edge of `clk` (the logic clock),
// which is where clk_sdram, the 180 degree shifted clock the controller feeds
// the chip, has its rising edge.
//
// Read data is held on DQ for READ_HOLD_CYCLES clocks starting two clocks after
// the command (CAS latency 2), which is forgiving about the exact sampling
// point; the point of these benches is the scheduler.
//
// CHECK_TIMING adds the AC rules the real chip enforces, in logic clocks of
// 11.57 ns (86.4 MHz):
//   * READ/WRITE only to an open bank, ACTIVATE only to a closed bank
//   * tRCD >= 2 clocks (ACTIVATE to READ/WRITE)
//   * tRC  >= 6 clocks (ACTIVATE to ACTIVATE of the same bank)
//   * tRP  >= 2 clocks after an auto-precharge read/write before the next ACTIVATE
//   * REFRESH only with all banks closed; no command for 6 clocks after it
//   * write data must not be floating (X/Z) when a WRITE is latched
//
module sdram_model16 #(
    parameter READ_HOLD_CYCLES = 3,
    parameter CHECK_TIMING = 1
) (
    inout  wire [15:0] DQ,
    input  wire [12:0] A,
    input  wire [1:0]  BA,
    input  wire        nCS,
    input  wire        nWE,
    input  wire        nRAS,
    input  wire        nCAS,
    input  wire        CLK,
    input  wire [1:0]  DQM,
    input  wire        clk        // logic side clock, for edge alignment
);

reg [15:0] mem [0:4194303];       // 4 M words = 8 MiB window
reg [12:0] row [0:3];
reg [3:0]  row_open = 0;

reg [15:0] dq_data;
reg [3:0]  dq_hold;

assign DQ = (dq_hold != 0) ? dq_data : 16'bz;

wire [2:0] cmd = {nRAS, nCAS, nWE};
localparam CMD_ACTIVATE = 3'b011;
localparam CMD_WRITE    = 3'b100;
localparam CMD_READ     = 3'b101;
localparam CMD_REFRESH  = 3'b001;
localparam CMD_PRECH    = 3'b010;
localparam CMD_MODE     = 3'b000;

wire [21:0] full_addr = {BA, row[BA][10:0], A[8:0]};

reg        rd_v1, rd_v2;
reg [21:0] rd_a1, rd_a2;

integer tick = 0;                 // logic clocks
integer act_tick  [0:3];
integer free_tick [0:3];          // earliest tick the bank may be activated again
integer rfc_tick = 0;             // no commands before this tick
integer errors_model = 0;
integer n_act = 0, n_rd = 0, n_wr = 0, n_ref = 0;
reg [15:0] mode_reg = 16'hffff;

integer i;
initial begin
    for (i = 0; i < 4194304; i = i + 1)
        mem[i] = 16'h0000;
    for (i = 0; i < 4; i = i + 1) begin
        row[i] = 13'd0;
        act_tick[i] = -100;
        free_tick[i] = 0;
    end
    dq_hold = 0;
    dq_data = 0;
    rd_v1   = 0;
    rd_v2   = 0;
end

task fail;
    input [255:0] msg;
    begin
        $display("SDRAM MODEL ERROR (%0s) at %0t, tick %0d, bank %0d", msg, $time, tick, BA);
        errors_model = errors_model + 1;
    end
endtask

always @(negedge clk) begin
    rd_v1 <= 1'b0;
    tick  <= tick + 1;

    if (dq_hold != 0)
        dq_hold <= dq_hold - 4'd1;

    if (!nCS) begin
        if (CHECK_TIMING && tick < rfc_tick && cmd != 3'b111)
            fail("command during tRFC");
        case (cmd)
            CMD_ACTIVATE: begin
                n_act = n_act + 1;
                if (CHECK_TIMING) begin
                    if (row_open[BA]) fail("ACTIVATE to an open bank");
                    if (tick - act_tick[BA] < 6) fail("tRC");
                    if (tick < free_tick[BA]) fail("tRP after auto-precharge");
                end
                row[BA] <= A;
                row_open[BA] <= 1'b1;
                act_tick[BA] <= tick;
            end
            CMD_WRITE: begin
                n_wr = n_wr + 1;
                if (CHECK_TIMING) begin
                    if (!row_open[BA]) fail("WRITE without ACTIVATE");
                    if (tick - act_tick[BA] < 2) fail("tRCD on WRITE");
                    if (^DQ === 1'bx) fail("WRITE with floating or driven-wrong DQ");
                end
                if (A[10]) begin
                    row_open[BA] <= 1'b0;
                    free_tick[BA] <= tick + 4;      // tWR + tRP
                end
                if (!DQM[0]) mem[full_addr][7:0]  <= DQ[7:0];
                if (!DQM[1]) mem[full_addr][15:8] <= DQ[15:8];
            end
            CMD_READ: begin
                n_rd = n_rd + 1;
                if (CHECK_TIMING) begin
                    if (!row_open[BA]) fail("READ without ACTIVATE");
                    if (tick - act_tick[BA] < 2) fail("tRCD on READ");
                    if (row[BA][12:11] != 2'b00) fail("row outside the 8 MiB window");
                end
                if (A[10]) begin
                    row_open[BA] <= 1'b0;
                    free_tick[BA] <= tick + 3;      // tRP after the read
                end
                rd_v1 <= 1'b1;
                rd_a1 <= full_addr;
            end
            CMD_REFRESH: begin
                n_ref = n_ref + 1;
                if (CHECK_TIMING) begin
                    if (row_open != 4'b0000) fail("REFRESH with a bank open");
                    if (tick < free_tick[0] || tick < free_tick[1] ||
                        tick < free_tick[2] || tick < free_tick[3]) fail("REFRESH before tRP");
                end
                rfc_tick <= tick + 6;
            end
            CMD_PRECH: begin
                if (A[10]) row_open <= 4'b0000; else row_open[BA] <= 1'b0;
            end
            CMD_MODE: begin
                mode_reg <= {3'b000, A};
            end
            default: ;
        endcase
    end

    // CAS 2: present the data two clocks later and hold it long
    // enough for the controller's sampling window.
    rd_v2 <= rd_v1;
    rd_a2 <= rd_a1;
    if (rd_v2) begin
        dq_data <= mem[rd_a2];
        dq_hold <= READ_HOLD_CYCLES;
    end
end

endmodule
