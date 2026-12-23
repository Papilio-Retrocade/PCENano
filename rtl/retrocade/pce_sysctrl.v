/*
    pce_sysctrl.v

    System control interface from/via the FPGA Companion MCU, for PCENano.

    Derived from MiSTle-Dev/snescore src/mistle/sysctrl.v (Till Harbaum).
    Changed: the config values of the PC Engine menu (see pce.xml) instead of
    the SNES ones, the machine runs from power-up (the core is held in reset by
    the top level until a game is loaded), and the menu ROM is pce_xml.hex.
*/

module pce_sysctrl (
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

  // values controlled by the OSD (see pce.xml)
  output	    system_reset,        // "R"
  output reg	    system_buttons_order,// "S"
  output reg [1:0]  cfg_pad,             // "P" 0 = 2 button, 1 = 6 button, 2 = SF2
  output reg	    cfg_sprites32,       // "L" 0 = 16, 1 = 32 sprites per line
  output reg [1:0]  cfg_scanline,        // "C" 0/25/50/100 %
  output reg [1:0]  cfg_zoom,            // "Z" 0 = integer, 1 = stretch, 2 = smooth
  output reg [3:0]  cfg_volume           // "V" 0..10
);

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

// menu ROM, the gzipped pce.xml:  gzip -n -9 pce.xml; xxd -c1 -p pce.xml.gz > pce_xml.hex
reg [9:0] menu_rom_addr;
reg [7:0] menu_rom_data;
reg [7:0] pce_xml[1024];
initial $readmemh("pce_xml.hex", pce_xml);

always @(posedge clk)
     menu_rom_data <= pce_xml[menu_rom_addr];

always @(posedge clk) begin
   if(reset) begin
      state <= 4'd0;
      main_reset <= 1'b0;
      system_buttons_order <= 1'b1;   // default YX/BA
      cfg_pad <= 2'd0;
      cfg_sprites32 <= 1'b0;
      cfg_scanline <= 2'd0;
      cfg_zoom <= 2'd1;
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
	    menu_rom_addr <= 10'h000;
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
                   if(id == "S") system_buttons_order <= data_in[0];
                   if(id == "P") cfg_pad <= data_in[1:0];
                   if(id == "L") cfg_sprites32 <= data_in[0];
                   if(id == "C") cfg_scanline <= data_in[1:0];
                   if(id == "Z") cfg_zoom <= data_in[1:0];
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
	       menu_rom_addr <= menu_rom_addr + 10'd1;
	    end
         end
      end
   end
end

endmodule
