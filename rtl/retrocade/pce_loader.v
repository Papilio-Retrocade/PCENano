//
// pce_loader.v - copies the mounted .pce / .sgx image from the SD card into SDRAM.
//
// The Companion (ESP32) mounts the file the user picked and reports its size
// and the file selector index (0 = HuCard, 1 = SuperGrafx). This module then
// reads the file sector by sector through sd_card, buffers each sector (the
// card delivers a byte every ~90 ns, the SDRAM write port takes a byte every
// ~250 ns) and writes it byte by byte through the controller's loader port.
//
// The image is written to SDRAM address 0 including a copier header, exactly
// like rtl/tang/rom_loader.v does. When the last byte has really reached the
// memory it publishes
//   rom_sz     = size >> 16               (the ROM size code expected by pce_top)
//   rom_offset = 512 for a 512 byte copier header (size & 0x3ff == 0x200), else 0
//   sgx_mode   = the SuperGrafx file selector was used
// `loading` is high for the whole transfer; the top level keeps the core in
// reset while it is.
//
module pce_loader (
    input  wire        clk,
    input  wire        resetn,

    // from sd_card
    input  wire        image_mounted,      // one clock pulse
    input  wire [23:0] image_size,
    input  wire [7:0]  image_target,
    output reg         sd_rd,
    output wire        sd_drive,
    output reg  [31:0] sd_sector,
    input  wire        sd_busy,
    input  wire        sd_done,
    input  wire        sd_outen,
    input  wire [8:0]  sd_outaddr,
    input  wire [7:0]  sd_outdata,

    // SDRAM loader port
    output reg         ld_wr,
    output reg  [22:0] ld_addr,
    output reg  [7:0]  ld_data,
    input  wire        ld_busy,
    input  wire        ld_idle,

    output reg         loading,
    output reg         image_valid,
    output reg  [7:0]  rom_sz,
    output reg  [22:0] rom_offset,
    output reg         sgx_mode
);

localparam MAX_SIZE = 24'h40_0000 + 24'h200;     // 4 MiB plus a copier header

localparam S_IDLE  = 3'd0;
localparam S_READ  = 3'd1;   // sector requested, filling the buffer
localparam S_FETCH = 3'd2;   // buffer address presented
localparam S_PUT   = 3'd3;   // byte available: hand it to the SDRAM port
localparam S_NEXT  = 3'd4;   // sector done
localparam S_FLUSH = 3'd5;   // wait for the last write to reach the memory

reg [2:0]  state;
reg [23:0] size;
reg [23:0] remaining;        // bytes still to write
reg [22:0] wr_ptr;
reg [8:0]  idx;
reg [7:0]  tgt;
assign sd_drive = tgt[0];

reg [7:0] sbuf [0:511];
reg [7:0] sbuf_q;
always @(posedge clk) begin
    if (sd_outen)
        sbuf[sd_outaddr] <= sd_outdata;
    sbuf_q <= sbuf[idx];
end

always @(posedge clk) begin
    ld_wr <= 1'b0;

    if (!resetn) begin
        state       <= S_IDLE;
        sd_rd       <= 1'b0;
        sd_sector   <= 32'd0;
        ld_wr       <= 1'b0;
        ld_addr     <= 23'd0;
        ld_data     <= 8'd0;
        loading     <= 1'b0;
        image_valid <= 1'b0;
        rom_sz      <= 8'd0;
        rom_offset  <= 23'd0;
        sgx_mode    <= 1'b0;
        size        <= 24'd0;
        remaining   <= 24'd0;
        wr_ptr      <= 23'd0;
        idx         <= 9'd0;
        tgt         <= 8'd0;
    end else begin
        if (sd_busy)
            sd_rd <= 1'b0;

        case (state)
        S_IDLE: begin
            // An eject is reported as a mount with size 0: ignore it.
            if (image_mounted && image_size != 24'd0) begin
                if (image_size > MAX_SIZE) begin
                    // too big for the 4 MiB window: refuse, keep what is loaded
                    state <= S_IDLE;
                end else begin
                    size        <= image_size;
                    remaining   <= image_size;
                    tgt         <= image_target;
                    wr_ptr      <= 23'd0;
                    sd_sector   <= 32'd0;
                    sd_rd       <= 1'b1;
                    loading     <= 1'b1;
                    image_valid <= 1'b0;
                    state       <= S_READ;
                end
            end
        end

        S_READ: begin
            if (sd_done) begin
                idx   <= 9'd0;
                state <= S_FETCH;
            end
        end

        // sbuf_q follows idx one clock later
        S_FETCH: state <= S_PUT;

        S_PUT: begin
            if (!ld_busy && !ld_wr) begin
                ld_wr     <= 1'b1;
                ld_addr   <= wr_ptr;
                ld_data   <= sbuf_q;
                wr_ptr    <= wr_ptr + 23'd1;
                remaining <= remaining - 24'd1;
                idx       <= idx + 9'd1;
                if (remaining == 24'd1) begin
                    state <= S_FLUSH;
                end else if (idx == 9'd511) begin
                    state <= S_NEXT;
                end else begin
                    state <= S_FETCH;
                end
            end
        end

        S_NEXT: begin
            sd_sector <= sd_sector + 32'd1;
            sd_rd     <= 1'b1;
            state     <= S_READ;
        end

        S_FLUSH: begin
            if (!ld_wr && ld_idle) begin
                rom_sz      <= size[23:16];
                rom_offset  <= (size[9:0] == 10'h200) ? 23'd512 : 23'd0;
                sgx_mode    <= (tgt == 8'd1);
                image_valid <= 1'b1;
                loading     <= 1'b0;
                state       <= S_IDLE;
            end
        end

        default: state <= S_IDLE;
        endcase
    end
end

endmodule
