module sega8_machine #(
    parameter CART_RAM_BITS = 15  // 0: no cartridge RAM; 15: both 16 KiB pages
) (
    input wire clk, reset, gg, pause,
    input wire [4:0] mapper,       // cartridge board, latched before reset is released
    input wire media_change,       // erases the volatile EEPROM of a new cartridge
    input wire [6:0] pad,
    output wire [21:0] rom_addr,
    output wire rom_rd,
    input wire [7:0] rom_data,
    input wire rom_ready,
    output wire ram_clearing,      // high while a new cartridge wipes the cartridge RAM (hold reset)
    output wire pixel_ce,
    output reg [8:0] x, y,
    output reg [23:0] rgb,
    output reg hsync, vsync, hblank, vblank,
    output wire mode224, mode240,
    output wire signed [15:0] audio_l, audio_r
);
    // At 26.87 MHz one 15-clock pattern advances 2 CPU, 6 VDP and 3 pixel ticks.
    reg [3:0] phase;
    always @(posedge clk)
        if (reset || phase == 14) phase <= 0;
        else phase <= phase + 1'b1;
    wire cpu_ce = phase == 5 || phase == 12;
    wire cpu_step = cpu_ce && !pause;
    wire pixel_phase = phase == 0 || phase == 5 || phase == 10;
    wire vdp_ce = pixel_phase || phase == 2 || phase == 7 || phase == 12;
    assign pixel_ce = !reset && pixel_phase;

    wire [15:0] addr;
    wire [7:0] cpu_out, cpu_in, io_data, vdp_data;
    wire mreq_n, iorq_n, rd_n, wr_n, m1_n, irq_n;
    wire io_access = !iorq_n && m1_n;
    wire [1:0] io_page = addr[7:6];
    wire [1:0] slot = addr[15:14];
    wire mem_write = !mreq_n && !wr_n;
    wire work_sel = slot == 3;
    // T80s drives WR_n for exactly one CPU enable, so this fires once per write.
    wire wr = mem_write && cpu_step;
    wire [7:0] d = cpu_out;

    // Cartridge boards; firmware/sega8_mapper.h uses the same numbers.
    localparam SEGA = 0, NONE = 1, CODEMASTERS = 2, KOREAN = 3, KOREAN_V2 = 4,
               MSX8K = 5, NEMESIS = 6, JANGGUN = 7, PAK4 = 8, HICOM = 9,
               MULTI32K = 10, KOREAN188 = 11, SEOJIN = 12, M16K32K_V1 = 13,
               M16K32K_V2 = 14, M2X16K_V1 = 15, M2X16K_V2 = 16, M32K16K = 17,
               MULTI8K = 18, ZEMINA4X8K = 19, ZEMINA16K32K = 20, HWASUNG = 21,
               MSX16K = 22, EEPROM = 23;
    wire sega_ram = mapper == SEGA || mapper == KOREAN_V2;
    wire sega_banks = sega_ram || mapper == EEPROM;
    wire fixed_1k = mapper == SEGA || mapper == KOREAN || mapper == SEOJIN || mapper == EEPROM;

    // Every board is reduced to six 8 KiB ROM pages for $0000-$BFFF.
    reg [8:0] p0, p1, p2, p3, p4, p5;
    reg [7:0] r0, r1, r2, r3;      // board-specific raw registers
    reg high_ff;                   // $8000-$BFFF reads open bus
    reg ram_enable, upper_ram, ram_page, cm_ram, eeprom_on;
    reg eeprom_cs;

    function [8:0] lo(input [7:0] bank); lo = {bank, 1'b0}; endfunction
    function [8:0] hi(input [7:0] bank); hi = {bank, 1'b1}; endfunction
    function [7:0] seojin_bank(input [7:0] game, input [7:0] bank);
        seojin_bank = {3'd0, game[3:0], 1'b0} | bank;
    endfunction

    // Banks for slots 1 and 2 of the multi-carts with a 16/32 KiB base.
    task set_banks12(input [7:0] b1, input [7:0] b2);
        begin p2 <= lo(b1); p3 <= hi(b1); p4 <= lo(b2); p5 <= hi(b2); end
    endtask
    task set_32k(input [7:0] page);
        begin
            p0 <= {page[6:0], 2'd0}; p1 <= {page[6:0], 2'd1};
            p2 <= {page[6:0], 2'd2}; p3 <= {page[6:0], 2'd3};
            p4 <= {page[6:0], 2'd0}; p5 <= {page[6:0], 2'd1};
        end
    endtask
    task set_2x16k(input [7:0] b0, input [7:0] b1, input mirror);
        begin
            p0 <= lo(b0); p1 <= hi(b0); p2 <= lo(b1); p3 <= hi(b1);
            p4 <= hi(b1); p5 <= lo(b1);
            high_ff <= !mirror;
        end
    endtask
    // MULTI_32K_16K: 32 KiB base `base`, fixed 16 KiB system pages and the
    // last 8 KiB page `last`, arranged by a 4-bit mode.
    task set_32k16k(input [3:0] mode, input [5:0] base);
        reg [8:0] b;
        begin
            b = {1'b0, base, 2'd0};
            {p0, p1, p2, p3, p4, p5} <= {6{9'h0ff}};
            case (mode)
                0: {p0, p1, p2, p3} <= {b, b + 9'd1, b, b + 9'd1};
                1: {p0, p1, p2, p3} <= {b + 9'd2, b + 9'd3, b + 9'd2, b + 9'd3};
                2, 3: {p0, p1, p2, p3} <= {b, b + 9'd1, b + 9'd2, b + 9'd3};
                4: {p0, p1, p2, p3} <= {9'h080, 9'h081, b, b + 9'd1};
                5: {p0, p1, p2, p3} <= {9'h080, 9'h081, b + 9'd2, b + 9'd3};
                6: {p0, p1, p2, p3, p4, p5} <= {9'h080, 9'h081, 9'h0fe, 9'h0ff, b, b + 9'd1};
                7: {p0, p1, p2, p3, p4, p5} <= {9'h080, 9'h081, 9'h0fe, 9'h0ff, b + 9'd2, b + 9'd3};
                8: {p0, p1, p2, p3, p4, p5} <= {9'h080, 9'h081, b, b + 9'd1, b + 9'd1, b};
                9: {p0, p1, p2, p3, p4, p5} <= {9'h080, 9'h081, b + 9'd2, b + 9'd3, b + 9'd3, b + 9'd2};
                10: {p0, p1, p2, p3, p4, p5} <= {9'h080, 9'h081, b, b + 9'd1, b + 9'd2, b + 9'd3};
                11: {p0, p1, p2, p3, p4, p5} <= {9'h080, 9'h081, b + 9'd2, b + 9'd3, b, b + 9'd1};
                default: ;
            endcase
        end
    endtask
    task set_zemina4x8k(input [7:0] v);
        begin
            p2 <= {1'b0, v ^ 8'h01}; p3 <= {1'b0, v};
            p4 <= {1'b0, v ^ 8'h03}; p5 <= {1'b0, v ^ 8'h02};
            p0 <= v[7] ? {1'b0, v ^ 8'h03} : 9'h03c;
            p1 <= v[7] ? {1'b0, v ^ 8'h02} : 9'h03c;
        end
    endtask

    always @(posedge clk) begin
        if (reset) begin
            {p0, p1, p2, p3, p4, p5} <= {9'd0, 9'd1, 9'd2, 9'd3, 9'd4, 9'd5};
            {r0, r1, r2, r3} <= 0;
            high_ff <= 0;
            ram_enable <= 0;
            upper_ram <= 0;
            ram_page <= 0;
            cm_ram <= 0;
            eeprom_on <= 0;
            eeprom_cs <= 0;
            case (mapper)
                CODEMASTERS, KOREAN_V2, PAK4, M16K32K_V1, M16K32K_V2, HWASUNG:
                    {p4, p5} <= {9'd0, 9'd1};
                MSX16K: {p2, p3, p4, p5} <= {9'd0, 9'd1, 9'd0, 9'd1};
                ZEMINA16K32K: {p4, p5} <= {9'd2, 9'd3};
                NEMESIS: p0 <= 9'h1ff;
                HICOM, MULTI32K: {p4, p5} <= {9'd0, 9'd1};
                KOREAN188: {p2, p3, p4, p5} <= 0;
                MULTI8K: {p1, p2, p3, p4, p5} <= 0;
                ZEMINA4X8K: begin
                    {p0, p1, p2, p3, p4, p5} <= {9'h03c, 9'h03c, 9'd1, 9'd0, 9'd3, 9'd2};
                end
                M2X16K_V1, M2X16K_V2: high_ff <= 1;
                M32K16K: {p0, p1, p2, p3, p4, p5} <= {9'd0, 9'd1, 9'd0, 9'd1, 9'h0ff, 9'h0ff};
                SEOJIN: {r0, r1, r2} <= {8'd0, 8'd1, 8'd2};
                default: ;
            endcase
        end else if (wr) begin
            if (sega_banks && addr[15:2] == 14'h3fff) case (addr[1:0])
                0: if (mapper == EEPROM) eeprom_on <= d[3];
                   else begin
                       ram_enable <= d[3];
                       upper_ram <= d[4];
                       ram_page <= d[2];
                   end
                1: begin p0 <= lo(d); p1 <= hi(d); end
                2: begin p2 <= lo(d); p3 <= hi(d); end
                3: begin p4 <= lo(d); p5 <= hi(d); end
            endcase
            case (mapper)
                CODEMASTERS: case (addr)
                    16'h0000: begin p0 <= lo(d); p1 <= hi(d); end
                    16'h4000: begin p2 <= lo(d); p3 <= hi(d); cm_ram <= d[7]; end
                    16'h8000: begin p4 <= lo(d); p5 <= hi(d); end
                    default: ;
                endcase
                KOREAN: if (addr == 16'ha000) begin p4 <= lo(d); p5 <= hi(d); end
                KOREAN_V2: case (addr)
                    16'h4000: begin p2 <= lo(d); p3 <= hi(d); end
                    16'h8000: begin p4 <= lo(d); p5 <= hi(d); end
                    default: ;
                endcase
                MSX8K, NEMESIS: case (addr)
                    16'h0000: p4 <= {1'b0, d};
                    16'h0001: p5 <= {1'b0, d};
                    16'h0002: p2 <= {1'b0, d};
                    16'h0003: p3 <= {1'b0, d};
                    default: ;
                endcase
                JANGGUN: case (addr)
                    16'h4000: p2 <= {1'b0, d};
                    16'h6000: p3 <= {1'b0, d};
                    16'h8000: p4 <= {1'b0, d};
                    16'ha000: p5 <= {1'b0, d};
                    16'hfffd: begin p0 <= {3'd0, d[4:0], 1'b0}; p1 <= {3'd0, d[4:0], 1'b1}; end
                    16'hfffe: begin p2 <= {3'd0, d[4:0], 1'b0}; p3 <= {3'd0, d[4:0], 1'b1}; end
                    16'hffff: begin p4 <= {3'd0, d[4:0], 1'b0}; p5 <= {3'd0, d[4:0], 1'b1}; end
                    default: ;
                endcase
                PAK4: case (addr)
                    16'h3ffe: begin
                        r0 <= d;
                        p0 <= lo(d); p1 <= hi(d);
                        p4 <= lo((d & 8'h30) + r2); p5 <= hi((d & 8'h30) + r2);
                    end
                    16'h7fff: begin p2 <= lo(d); p3 <= hi(d); end
                    16'hbfff: begin
                        r2 <= d;
                        p4 <= lo((r0 & 8'h30) + d); p5 <= hi((r0 & 8'h30) + d);
                    end
                    default: ;
                endcase
                HICOM: if (addr == 16'hffff) set_32k(d);
                MULTI32K: if (addr == 16'h2000) set_32k(d);
                KOREAN188: if (addr == 16'h2000) begin
                    p2 <= {1'b0, d ^ 8'h1f}; p3 <= {1'b0, d ^ 8'h1e};
                    p4 <= {1'b0, d ^ 8'h1d}; p5 <= {1'b0, d ^ 8'h1c};
                end
                SEOJIN: case (addr)
                    16'hfff0: begin
                        r3 <= d;
                        p0 <= lo(seojin_bank(d, r0)); p1 <= hi(seojin_bank(d, r0));
                        p2 <= lo(seojin_bank(d, r1)); p3 <= hi(seojin_bank(d, r1));
                        p4 <= lo(seojin_bank(d, r2)); p5 <= hi(seojin_bank(d, r2));
                    end
                    16'hfffd: begin r0 <= d; p0 <= lo(seojin_bank(r3, d)); p1 <= hi(seojin_bank(r3, d)); end
                    16'hfffe: begin r1 <= d; p2 <= lo(seojin_bank(r3, d)); p3 <= hi(seojin_bank(r3, d)); end
                    16'hffff: begin r2 <= d; p4 <= lo(seojin_bank(r3, d)); p5 <= hi(seojin_bank(r3, d)); end
                    default: ;
                endcase
                M16K32K_V1: case (addr & 16'hbfef)
                    16'hbfe5: begin
                        r0 <= {d[6:0], 1'b0};
                        p0 <= lo({d[6:0], 1'b0}); p1 <= hi({d[6:0], 1'b0});
                        set_banks12({d[6:0], 1'b1}, {d[6:0], 1'b1});
                    end
                    16'hbfee: begin
                        p2 <= lo(r0 + (d & (r0 >= 8'h20 ? 8'h1f : 8'h0f)));
                        p3 <= hi(r0 + (d & (r0 >= 8'h20 ? 8'h1f : 8'h0f)));
                    end
                    16'hbfef: begin
                        p4 <= lo(r0 + (d & (r0 >= 8'h20 ? 8'h1f : 8'h0f)));
                        p5 <= hi(r0 + (d & (r0 >= 8'h20 ? 8'h1f : 8'h0f)));
                    end
                    default: ;
                endcase
                M16K32K_V2: case (addr)
                    16'hfff0: begin
                        r0 <= {d[6:0], 1'b0};
                        p0 <= lo({d[6:0], 1'b0}); p1 <= hi({d[6:0], 1'b0});
                        set_banks12({d[6:0], 1'b1}, {d[6:0], 1'b0});
                    end
                    16'hfffe: begin p2 <= lo(r0 + (d & 8'h0f)); p3 <= hi(r0 + (d & 8'h0f)); end
                    16'hffff: begin p4 <= lo(r0 + (d & 8'h0f)); p5 <= hi(r0 + (d & 8'h0f)); end
                    default: ;
                endcase
                M2X16K_V1: if (addr == 16'hfffe) begin
                    if (d[6]) set_2x16k(d & 8'h1e, (d & 8'h1e) + 8'd1, d[6:5] == 2'd1);
                    else set_2x16k(8'd0, d & 8'h1f, d[6:5] == 2'd1);
                end
                M2X16K_V2: if (addr == 16'hbffc) case (d[7:6])
                    0: set_2x16k(d & 8'h3e, (d & 8'h3e) + 8'd1, 0);
                    1: set_2x16k(d & 8'h3f, d & 8'h3f, 0);
                    2: set_2x16k(8'h20, d & 8'h3f, 0);
                    3: set_2x16k(8'h20, d & 8'h3f, 1);
                endcase
                M32K16K: if (addr == 16'hfff3) begin
                    r0 <= {r0[7:1], d[0]};
                    r1 <= {2'd0, r1[5], d[5:1]};
                    set_32k16k({r0[3:1], d[0]}, {r1[5], d[5:1]});
                end else if (addr == 16'hfffc) begin
                    r0 <= {4'd0, d[7:5], r0[0]};
                    r1 <= {2'd0, d[4], r1[4:0]};
                    set_32k16k({d[7:5], r0[0]}, {d[4], r1[4:0]});
                end
                MULTI8K: case (addr & 16'hff00)
                    16'h0000: p4 <= {1'b0, d};
                    16'h0100: p2 <= {1'b0, d};
                    16'h0200: begin p5 <= {1'b0, d}; p1 <= {1'b0, d}; end
                    16'h0300: p3 <= {1'b0, d};
                    default: ;
                endcase
                ZEMINA4X8K: if (addr == 16'h8000)
                    set_zemina4x8k(p3[7:0] == 8'hff ? d ^ 8'h22 : d);
                ZEMINA16K32K: if (addr == 16'h0000) begin
                    if (d[7:4] == 4'hf) set_banks12(8'd1, 8'd1);
                    else set_banks12({3'd0, ~d[7:4], 1'b0}, {3'd0, ~d[7:4], 1'b0} + 8'd1);
                end
                HWASUNG: if (addr == 16'h2000) begin
                    if (d[0]) set_banks12(8'd3, 8'd4);
                    else set_banks12(8'd1, 8'd2);
                end
                MSX16K: if (slot == 2) begin p4 <= lo(d); p5 <= hi(d); end
                EEPROM: if (addr == 16'h8000 && eeprom_on) eeprom_cs <= d[2];
                default: ;
            endcase
        end
    end

    wire eeprom_do;
    sega8_eeprom eeprom (
        .clk(clk), .erase(media_change), .restart(wr && mapper == EEPROM && addr == 16'hfffc && d[7]),
        .write(wr && mapper == EEPROM && eeprom_on && addr == 16'h8000),
        .cs(d[2]), .sk(d[1]), .di(d[0]), .dout(eeprom_do)
    );

    wire save_sel = (sega_ram && ram_enable && slot == 2) ||
                    (sega_ram && upper_ram && work_sel) ||
                    (mapper == CODEMASTERS && cm_ram && addr[15:13] == 3'b101);
    // Board registers at $8000 are not RAM even while RAM is paged there.
    wire save_write = save_sel && !(mapper == KOREAN_V2 && addr == 16'h8000);
    wire eeprom_read = mapper == EEPROM && eeprom_on && addr == 16'h8000;
    wire open_bus = high_ff && slot == 2;
    reg [8:0] page;
    always @* case (addr[15:13])
        0: page = p0;
        1: page = p1;
        2: page = p2;
        3: page = p3;
        4: page = p4;
        default: page = p5;
    endcase
    wire first_1k = fixed_1k && addr[15:10] == 0;
    wire swap_bits = mapper == JANGGUN && page[7];
    wire [8:0] rom_page = first_1k ? (mapper == SEOJIN ? {3'd0, r3[3:0], 2'd0} : 9'd0) :
                          mapper == JANGGUN ? {3'd0, page[5:0]} : page;
    assign rom_addr = {rom_page, addr[12:0]};

    (* syn_ramstyle = "block_ram" *) reg [7:0] work_ram [0:8191];
    reg [7:0] work_data;
    always @(posedge clk) begin
        if (work_sel && !(sega_ram && upper_ram) && wr) work_ram[addr[12:0]] <= cpu_out;
        work_data <= work_ram[addr[12:0]];
    end
    wire [7:0] save_data;
    generate if (CART_RAM_BITS > 0) begin : cart_ram
        (* syn_ramstyle = "block_ram" *) reg [7:0] mem [0:(1<<CART_RAM_BITS)-1];
        wire [14:0] save_addr = mapper == CODEMASTERS ? {2'b0, addr[12:0]} :
                                {ram_page && !work_sel, addr[13:0]};
        reg [7:0] q;
        // A new cartridge (media_change) wipes the cartridge RAM: one pass over every address with
        // zeros, while ram_clearing holds the console in reset. A console Reset keeps the contents.
        reg [CART_RAM_BITS:0] sw_addr = 0;
        wire sweeping = media_change && !sw_addr[CART_RAM_BITS];
        wire [CART_RAM_BITS-1:0] mem_addr = sweeping ? sw_addr[CART_RAM_BITS-1:0] : save_addr[CART_RAM_BITS-1:0];
        always @(posedge clk) begin
            if (!media_change) sw_addr <= 0;
            else if (!sw_addr[CART_RAM_BITS]) sw_addr <= sw_addr + 1'b1;
            if (sweeping || (save_write && wr)) mem[mem_addr] <= sweeping ? 8'h00 : cpu_out;
            q <= mem[mem_addr];
        end
        assign save_data = q;
        assign ram_clearing = sweeping;
    end else begin : no_cart_ram
        assign save_data = 8'hff;
        assign ram_clearing = 1'b0;
    end endgenerate

    // A one-master-clock cache response can arrive between two Z80 enables.
    wire cart_read = !mreq_n && !rd_n && !work_sel && !save_sel && !eeprom_read && !open_bus;
    reg byte_valid;
    reg [7:0] byte_latch;
    assign rom_rd = !reset && cart_read && !byte_valid;
    always @(posedge clk) begin
        if (reset || !cart_read) byte_valid <= 0;
        else if (rom_rd && rom_ready) begin
            byte_valid <= 1;
            byte_latch <= rom_data;
        end
    end
    wire cpu_wait_n = !cart_read || byte_valid || rom_ready;
    wire [7:0] rom_byte = byte_valid ? byte_latch : rom_data;
    wire gg_port = gg && addr[7:3] == 0;
    wire controller_sel = io_page == 3 || (gg_port && addr[2:0] <= 5);
    assign cpu_in = !iorq_n ? (!m1_n ? 8'hff : controller_sel ? io_data :
                               (io_page == 1 || io_page == 2) ? vdp_data : 8'hff) :
                    save_sel ? save_data : work_sel ? work_data :
                    eeprom_read ? {5'd0, eeprom_cs, 1'b1, eeprom_do} : open_bus ? 8'hff :
                    swap_bits ? {rom_byte[0], rom_byte[1], rom_byte[2], rom_byte[3],
                                 rom_byte[4], rom_byte[5], rom_byte[6], rom_byte[7]} : mapper == SEOJIN ? rom_byte ^ 8'h80 : rom_byte;
    T80s #(.T2Write(0)) cpu (
        .CLK(clk), .CEN(cpu_step), .RESET_n(!reset), .WAIT_n(cpu_wait_n),
        .BUSRQ_n(1'b1), .OUT0(1'b0), .NMI_n(gg || !pad[6]), .INT_n(irq_n),
        .A(addr), .DI(cpu_in), .DO(cpu_out), .MREQ_n(mreq_n), .IORQ_n(iorq_n),
        .M1_n(m1_n), .RD_n(rd_n), .WR_n(wr_n)
    );

    wire hl;
    io pads (
        .clk(clk), .RESET_n(!reset), .A(addr[7:0]), .D_in(cpu_out), .D_out(io_data),
        .RD_n(rd_n || !io_access || !controller_sel),
        .WR_n(wr_n || !io_access || io_page != 0 || (!addr[0] && !gg_port)),
        .gg(gg), .systeme(1'b0), .region(1'b0), .pal(1'b0), .HL_out(hl),
        .Pause(!pad[6]), .J1_up(!pad[0]), .J1_down(!pad[1]), .J1_left(!pad[2]),
        .J1_right(!pad[3]), .J1_tl(!pad[4]), .J1_tr(!pad[5]), .J1_th(1'b1),
        .J1_start(!pad[6]), .J1_coin(1'b1), .J1_a3(1'b1),
        .J2_up(1'b1), .J2_down(1'b1), .J2_left(1'b1), .J2_right(1'b1),
        .J2_tl(1'b1), .J2_tr(1'b1), .J2_th(1'b1), .J2_start(1'b1),
        .J2_coin(1'b1), .J2_a3(1'b1), .E0Type(2'd0), .E1Use(1'b0), .E2Use(1'b0),
        .E0(8'd0), .F2(8'd0), .F3(8'd0), .has_paddle(1'b0), .has_pedal(1'b0),
        .paddle(8'd0), .paddle2(8'd0), .pedal(8'd0)
    );

    reg [7:0] stereo;
    always @(posedge clk)
        if (reset) stereo <= 8'hff;
        else if (gg_port && addr[2:0] == 6 && io_access && !wr_n) stereo <= cpu_out;
    wire signed [10:0] psg_l, psg_r;
    jt89 psg (
        .clk(clk), .clk_en(cpu_ce), .rst(reset), .din(cpu_out),
        .wr_n(!io_access || io_page != 1 || wr_n), .mux(stereo),
        .soundL(psg_l), .soundR(psg_r)
    );
    assign audio_l = {psg_l, 5'b0};
    assign audio_r = {psg_r, 5'b0};

    reg [8:0] dot, line;
    wire [11:0] bgr;
    vdp #(.MAX_SPPL(7)) display (
        .clk_sys(clk), .reset_n(!reset), .ce_vdp(vdp_ce), .ce_pix(pixel_ce),
        .ce_sp(1'b0), .sp64(1'b0), .gg(gg), .ggres(1'b0), .se_bank(1'b0),
        .WR_direct(1'b0), .A_direct(6'd0), .A(addr[7:0]), .D_in(cpu_out),
        .RD_n(rd_n || !io_access || (io_page != 1 && io_page != 2)),
        .WR_n(wr_n || !io_access || io_page != 2), .D_out(vdp_data), .HL(hl),
        .IRQ_n(irq_n), .x(dot), .y(line), .color(bgr), .palettemode(1'b0),
        .black_column(1'b0), .ysj_quirk(1'b0), .smode_M1(mode224), .smode_M3(mode240)
    );

    // Native discontinuous VDP counters, including the line advance in HBlank.
    wire [8:0] height = mode224 ? 224 : mode240 ? 240 : 192;
    wire [8:0] gg_top = mode224 ? 40 : mode240 ? 48 : 24;
    wire visible_x = dot >= 1 && dot <= 256;
    wire visible_y = line < height;
    wire lcd = dot >= 49 && dot <= 208 && line >= gg_top && line < gg_top + 9'd144;
    always @(posedge clk) begin
        if (reset) begin
            dot <= 488;
            line <= 0;
            x <= 488;
            y <= 0;
            hblank <= 1;
            vblank <= 0;
            hsync <= 0;
            vsync <= 0;
            rgb <= 0;
        end else if (pixel_ce) begin
            dot <= dot == 295 ? 9'd466 : dot + 1'b1;
            if (dot == 487)
                if (mode224 && line == 234) line <= 485;
                else if (!mode224 && mode240 && line == 261) line <= 0;
                else if (!mode224 && !mode240 && line == 218) line <= 469;
                else line <= line + 1'b1;
            x <= dot;
            y <= line;
            hsync <= dot >= 281 && dot < 475;
            vsync <= mode224 ? line >= 488 && line < 491 :
                     mode240 ? line >= 258 && line < 261 : line >= 472 && line < 475;
            hblank <= !visible_x;
            vblank <= !visible_y;
            rgb <= visible_x && visible_y && (!gg || lcd) ?
                   {{2{bgr[3:0]}}, {2{bgr[7:4]}}, {2{bgr[11:8]}}} : 24'd0;
        end
    end
endmodule
