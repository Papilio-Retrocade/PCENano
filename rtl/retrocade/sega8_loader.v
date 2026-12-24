//
// sega8_loader.v - copies the mounted Game Gear / Master System cartridge from the SD card into SDRAM.
//
// Derived from pce_loader.v of this repository (sector buffer, SD handshake, SDRAM write port).
// What is different for the Sega 8-bit core:
//   * a 512 byte copier header (file size = 512 mod 16 KiB) is skipped: it is the first sector, so
//     reading simply starts at sector 1 and the ROM starts at SDRAM address 0.
//   * Codemasters detection while streaming, with MAME's rule: ROM[0x7FE0] low nibble <= 9,
//     ROM[0x7FE3] in {0x93, 0x94, 0x95} and ROM[0x7FEF] = 0x00.
//   * image mask / last address for the cartridge mirror and hole logic of the top level (address
//     pins that a small ROM does not have mirror it; the space past a non power of two ROM reads 0xFF).
//   * game_gear: which file selector loaded the file (index 0 = Game Gear, 1 = Master System).
//   * new_media: one clock pulse when a new load starts (the top level turns it into media_change).
//
module sega8_loader (
    input  wire        clk,
    input  wire        resetn,

    // from sd_card
    input  wire        image_mounted,      // one clock pulse
    input  wire [23:0] image_size,
    input  wire [7:0]  image_target,       // file selector index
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
    output reg         game_gear,          // loaded through the Game Gear file selector
    output reg         codemasters,        // header rule matched
    output reg         new_media,          // pulse at the start of a load
    output reg  [21:0] rom_mask,           // OR of all written addresses
    output reg  [21:0] rom_last            // highest written address
);

localparam MAX_SIZE = 24'h40_0000 + 24'h200;     // 4 MiB plus a copier header

localparam S_IDLE  = 3'd0;
localparam S_READ  = 3'd1;   // sector requested, filling the buffer
localparam S_FETCH = 3'd2;   // buffer address presented
localparam S_PUT   = 3'd3;   // byte available: hand it to the SDRAM port
localparam S_NEXT  = 3'd4;   // sector done
localparam S_FLUSH = 3'd5;   // wait for the last write to reach the memory
localparam S_FIN   = 3'd6;   // publish game_gear / codemasters one clock before image_valid

reg [2:0]  state;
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

// Codemasters header bytes
reg [3:0] cm_nibble;
reg       cm_93_95;
reg       cm_zero;
wire      cm_match = cm_nibble <= 4'd9 && cm_93_95 && cm_zero;

always @(posedge clk) begin
    ld_wr     <= 1'b0;
    new_media <= 1'b0;

    if (!resetn) begin
        state       <= S_IDLE;
        sd_rd       <= 1'b0;
        sd_sector   <= 32'd0;
        ld_addr     <= 23'd0;
        ld_data     <= 8'd0;
        loading     <= 1'b0;
        image_valid <= 1'b0;
        game_gear   <= 1'b0;
        codemasters <= 1'b0;
        remaining   <= 24'd0;
        wr_ptr      <= 23'd0;
        idx         <= 9'd0;
        tgt         <= 8'd0;
        cm_nibble   <= 4'hf;
        cm_93_95    <= 1'b0;
        cm_zero     <= 1'b0;
        rom_mask    <= 22'd0;
        rom_last    <= 22'd0;
    end else begin
        if (sd_busy)
            sd_rd <= 1'b0;

        case (state)
        S_IDLE: begin
            // An eject is reported as a mount with size 0: ignore it.
            if (image_mounted && image_size != 24'd0) begin
                if (image_size > MAX_SIZE || image_size == 24'd512) begin
                    // too big for the 4 MiB window (or only a header): refuse, keep what is loaded
                    state <= S_IDLE;
                end else begin
                    // size = 512 mod 16 KiB: copier header, skip the first sector
                    if (image_size[13:0] == 14'h200) begin
                        remaining <= image_size - 24'd512;
                        sd_sector <= 32'd1;
                    end else begin
                        remaining <= image_size;
                        sd_sector <= 32'd0;
                    end
                    tgt         <= image_target;
                    wr_ptr      <= 23'd0;
                    sd_rd       <= 1'b1;
                    loading     <= 1'b1;
                    image_valid <= 1'b0;
                    new_media   <= 1'b1;
                    rom_mask    <= 22'd0;
                    rom_last    <= 22'd0;
                    cm_nibble   <= 4'hf;
                    cm_93_95    <= 1'b0;
                    cm_zero     <= 1'b0;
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
                rom_mask  <= wr_ptr == 23'd0 ? 22'd0 : rom_mask | wr_ptr[21:0];
                rom_last  <= wr_ptr[21:0];
                if (wr_ptr == 23'h7fe0) cm_nibble <= sbuf_q[3:0];
                if (wr_ptr == 23'h7fe3) cm_93_95  <= sbuf_q == 8'h93 || sbuf_q == 8'h94 || sbuf_q == 8'h95;
                if (wr_ptr == 23'h7fef) cm_zero   <= sbuf_q == 8'h00;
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
                game_gear   <= (tgt == 8'd0);
                codemasters <= cm_match;
                state       <= S_FIN;
            end
        end

        // the top level latches the board while the console is in reset, which ends with image_valid:
        // the flags must already be stable one clock earlier
        S_FIN: begin
            image_valid <= 1'b1;
            loading     <= 1'b0;
            state       <= S_IDLE;
        end

        default: state <= S_IDLE;
        endcase
    end
end

endmodule
