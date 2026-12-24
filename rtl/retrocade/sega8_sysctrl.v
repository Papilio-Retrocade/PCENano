/*
    sega8_sysctrl.v

    System control interface from/via the FPGA Companion MCU, for the Sega 8-bit core of PCENano.

    Derived from pce_sysctrl.v of this repository, which derives from MiSTle-Dev/snescore
    src/mistle/sysctrl.v (Till Harbaum). Changed: the config values of the Sega menu
    (see sega8.xml), a 2 KiB menu ROM (sega8_xml.hex), button order fixed to 0.
*/

module sega8_sysctrl (
  input		    clk,
  input		    reset,

  input		    data_in_strobe,
  input		    data_in_start,
  input [7:0]	    data_in,
  output reg [7:0]  data_out,

  // interrupt interface
  output	    int_out_n,
  input [7:0]	    int_in,
  output reg [7:0]  int_ack,

  // values controlled by the OSD (see sega8.xml)
  output	    system_reset,        // "R"
  output	    system_buttons_order,// fixed 0: Companion's Xbox pad mapping (see the top level)
  output reg [4:0]  cfg_board,           // "B" 0 = auto, then the board list of sega8.xml
  output reg	    cfg_gg_zoom,         // "Z" 0 = LCD 3x, 1 = full frame
  output reg [1:0]  cfg_scanline,        // "C" 0/25/50/100 %
  output reg [3:0]  cfg_volume           // "V" 0..10
);

assign system_buttons_order = 1'b0;

reg [3:0] state;
reg [7:0] command;
reg [7:0] id;

reg coldboot = 1'b1;
reg sys_int = 1'b1;

// the system control interrupt or any other interrupt (e,g sdc, hid, ...)
// activates the interrupt line to the MCU by pulling it low
assign int_out_n = (int_in != 8'h00 || sys_int)?1'b0:1'b1;

reg main_reset;
assign system_reset = main_reset;

// menu ROM, the gzipped sega8.xml:  gzip -n -9 sega8.xml; xxd -c1 -p sega8.xml.gz > sega8_xml.hex
reg [10:0] menu_rom_addr;
reg [7:0] menu_rom_data;
reg [7:0] sega8_xml[2048];
initial $readmemh("sega8_xml.hex", sega8_xml);

always @(posedge clk)
     menu_rom_data <= sega8_xml[menu_rom_addr];

always @(posedge clk) begin
   if(reset) begin
      state <= 4'd0;
      main_reset <= 1'b0;
      cfg_board <= 5'd0;
      cfg_gg_zoom <= 1'b0;
      cfg_scanline <= 2'd0;
      cfg_volume <= 4'd10;
      int_ack <= 8'h00;
      coldboot <= 1'b1;
      sys_int <= 1'b1;       // coldboot interrupt
   end
   else
   begin
      int_ack <= 8'h00;

      // iack bit 0 acknowledges the coldboot notification
      if(int_ack[0]) sys_int <= 1'b0;

      if(data_in_strobe) begin
        if(data_in_start) begin
            state <= 4'd0;
            command <= data_in;
	    menu_rom_addr <= 11'h000;
            data_out <= 8'h00;
        end else begin
            if(state != 4'd15) state <= state + 4'd1;

            // CMD 0: status data
            if(command == 8'd0) begin
                if(state == 4'd0) data_out <= 8'h5c;   // \ magic marker to identify a valid
                if(state == 4'd1) data_out <= 8'h42;   // / FPGA core
                if(state == 4'd2) data_out <= 8'h00;   // core id 0 = Generic core (menu from the core)
            end

            // CMD 3: return button state (no buttons on the Retrocade)
            if(command == 8'd3)
               data_out <= 8'h00;

            // CMD 4: config values (e.g. set by user via OSD)
            if(command == 8'd4) begin
               // second byte can be any character which identifies the variable to set
               if(state == 4'd0) id <= data_in;

                if(state == 4'd1) begin
                   if(id == "R") main_reset <= data_in[0];
                   if(id == "B") cfg_board <= data_in[4:0];
                   if(id == "Z") cfg_gg_zoom <= data_in[0];
                   if(id == "C") cfg_scanline <= data_in[1:0];
                   if(id == "V") cfg_volume <= data_in[3:0];
                end
            end

            // CMD 5: interrupt control
            if(command == 8'd5) begin
                // second byte acknowleges the interrupts
                if(state == 4'd0) int_ack <= data_in;

	        // interrupt[0] notifies the MCU of a FPGA cold boot e.g. if
                // the FPGA has been loaded via USB
                data_out <= { int_in[7:1], sys_int };
            end

            // CMD 6: read system interrupt source
            if(command == 8'd6) begin
                data_out <= { 7'b0000000, coldboot };
                // reading the interrupt source acknowledges the coldboot notification
                if(state == 4'd0) coldboot <= 1'b0;
            end

            // CMD 8: read (menu) config
            if(command == 8'd8) begin
	       data_out <= menu_rom_data;
	       menu_rom_addr <= menu_rom_addr + 11'd1;
	    end
         end
      end
   end
end

endmodule
