`timescale 1ns/1ps
//
// Behavioural 16-bit SDRAM (W9825G6KH class) for the Sega 8-bit Retrocade core, checked in
// nanoseconds, not clocks: the controller runs at 26.87 MHz, so the usual clock counts of the
// 86 MHz models do not apply. Commands are sampled on the rising edge of CLK (the chip clock, the
// inverted logic clock). Burst length 1, CAS latency 2, every access auto-precharges. Only
// bank 0 is stored (2 Mi words = the 4 MiB cartridge window); any other bank is an error.
//
//   tRCD 18 ns, tRC 60 ns, tRP 18 ns, tRAS 42 ns, tWR 14 ns, tRFC 60 ns, tMRD 2 clocks,
//   200 us power-up wait, refresh at least every 7.8 us once the refresh started,
//   read data valid tAC = 5.4 ns after the CAS latency edge and held 2.5 ns after the next one.
//
module sdram_model_sega8 (
    inout  wire [15:0] DQ,
    input  wire [12:0] A,
    input  wire [1:0]  BA,
    input  wire        nCS, nRAS, nCAS, nWE,
    input  wire        CLK,
    input  wire [1:0]  DQM
);
    parameter T_RCD = 18.0, T_RC = 60.0, T_RP = 18.0, T_RAS = 42.0, T_WR = 14.0, T_RFC = 60.0;
    parameter T_AC = 5.4, T_OH = 2.5, T_REFI = 7800.0;

    reg [15:0] mem [0:2097151];
    reg [12:0] row;
    reg        open = 0;
    real       t_act = -1000, t_free = 0, t_ref = -1000, t_mrs = -1000, t_last_ref = -1, t_prev_clk = 0, period = 37.2;
    integer    errors = 0, refreshes = 0, reads = 0, writes = 0, mrs_ok = 0, acts = 0;
    reg        init_pre = 0;
    reg [15:0] dq_val;
    reg        dq_en = 0;
    assign DQ = dq_en ? dq_val : 16'hzzzz;

    wire [2:0] cmd = {nRAS, nCAS, nWE};
    task fail(input [255:0] msg);
        begin errors = errors + 1; $display("SDRAM MODEL ERROR (%0s) at %0t ns", msg, $time/1000.0); end
    endtask
    always @(posedge CLK) begin : sample
        real now;
        now = $realtime;
        if (t_prev_clk != 0) period = now - t_prev_clk;
        t_prev_clk = now;
        if (refreshes >= 1 && now - t_last_ref > T_REFI + 1.0) begin
            fail("refresh interval exceeded"); t_last_ref = now;
        end
        if (!nCS) case (cmd)
        3'b111: ;                                           // NOP
        3'b010: begin                                       // PRECHARGE
            if (A[10]) begin open = 0; t_free = now + T_RP; init_pre = 1; end
        end
        3'b001: begin                                       // AUTO REFRESH
            if (open) fail("REFRESH with the bank open");
            if (now < t_free) fail("REFRESH too early");
            if (now < 200000.0) fail("REFRESH before the 200 us power-up wait");
            if (!init_pre) fail("REFRESH before the initial PRECHARGE ALL");
            t_free = now + T_RFC; refreshes = refreshes + 1; t_last_ref = now;
        end
        3'b000: begin                                       // MODE REGISTER SET
            if (open) fail("MRS with the bank open");
            if (A[2:0] != 3'b000 || A[6:4] != 3'b010 || A[9]) fail("unexpected mode register value");
            else mrs_ok = 1;
            t_mrs = now;
        end
        3'b011: begin                                       // ACTIVATE
            if (BA != 0) fail("bank other than 0");
            if (!mrs_ok) fail("ACTIVATE before the mode register was set");
            if (now - t_mrs < 2 * period - 0.5) fail("ACTIVATE inside tMRD");
            if (open) fail("ACTIVATE to an open bank");
            if (now - t_act < T_RC - 0.01) fail("tRC");
            if (now < t_free - 0.01) fail("tRP/tRFC");
            row = A; open = 1; t_act = now; acts = acts + 1;
        end
        3'b101: begin                                       // READ
            if (!open) fail("READ to a closed bank");
            if (now - t_act < T_RCD - 0.01) fail("tRCD (read)");
            reads = reads + 1;
            dq_val <= #(2 * period + T_AC) mem[{row[11:0], A[8:0]}];
            dq_en  <= #(2 * period + T_AC) 1'b1;
            dq_en  <= #(3 * period + T_OH) 1'b0;
            if (A[10]) begin open = 0; t_free = now + (T_RAS > now - t_act ? T_RAS - (now - t_act) : 0) + T_RP; end
        end
        3'b100: begin                                       // WRITE
            if (!open) fail("WRITE to a closed bank");
            if (now - t_act < T_RCD - 0.01) fail("tRCD (write)");
            writes = writes + 1;
            if (!DQM[0]) begin if (^DQ[7:0] === 1'bx) fail("write data X"); mem[{row[11:0], A[8:0]}][7:0] = DQ[7:0]; end
            if (!DQM[1]) begin if (^DQ[15:8] === 1'bx) fail("write data X"); mem[{row[11:0], A[8:0]}][15:8] = DQ[15:8]; end
            if (A[10]) begin open = 0; t_free = now + T_WR + T_RP + (T_RAS > now - t_act ? T_RAS - (now - t_act) : 0); end
        end
        default: fail("unknown command");
        endcase
    end
endmodule
