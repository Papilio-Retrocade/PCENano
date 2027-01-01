-- Differential test of the HuC6270 VRAM latency handling.
-- REF: VRAM_FAST=1 with a 1-CLK BSRAM-like VRAM (known-good path).
-- DUT: VRAM_FAST=0 with a 5-CLK SDRAM-like VRAM (SGX/CD configuration).
-- Both see the same VCE timing, CPU writes and VRAM image; the pixel stream
-- (BG + sprites after SATB DMA), VRR reads and VRAM-VRAM DMA must match.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_vdc_ddr3_latency is
	generic (
		CAP_DELAY : natural := 2;     -- VDC late capture delay (clk_sys after DCK_CE)
		DUT_LAT   : natural := 5;     -- fixed memory latency in clk_sys from address to RAM_DI (5 = SDRAM build)
		MODE_SEL  : natural := 0      -- 0 all, 1 5.37 MHz, 2 7.16 MHz, 3 10.74 MHz, 4 DMA/VRR only
	);
end entity;

architecture test of tb_vdc_ddr3_latency is
	constant T : time := 10 ns;
	type mem_t is array (0 to 65535) of std_logic_vector(15 downto 0);
	type pipe_t is array (1 to DUT_LAT) of std_logic_vector(15 downto 0);

	function hash(a : natural) return std_logic_vector is
		variable x : unsigned(63 downto 0);
		variable r : std_logic_vector(15 downto 0);
	begin
		x := to_unsigned(a + 12345, 32) * unsigned'(x"9E3779B1");
		r := std_logic_vector(x(31 downto 16));
		return r;
	end function;

	function init_vram return mem_t is
		variable m : mem_t;
		variable a : std_logic_vector(15 downto 0);
		variable i : natural;
	begin
		for k in 0 to 65535 loop
			m(k) := hash(k);
		end loop;
		-- 32x32 BAT, tiles 0x100-0x1FF (VRAM 0x1000-0x1FFF), all palettes
		for k in 0 to 1023 loop
			m(k) := std_logic_vector(to_unsigned(k mod 16, 4)) & "0001" & hash(k)(7 downto 0);
		end loop;
		-- 64 overlapping sprites of every size/flip at SATB 0x7F00
		for s in 0 to 63 loop
			i := 16#7F00# + s * 4;
			m(i)     := std_logic_vector(to_unsigned(64 + 8 + s * 3, 16));
			m(i + 1) := std_logic_vector(to_unsigned(32 + (s * 37) mod 240, 16));
			m(i + 2) := std_logic_vector(to_unsigned((16#100# + s * 16) * 2, 16));
			a := (others => '0');
			a(3 downto 0) := std_logic_vector(to_unsigned(s mod 16, 4));
			if s mod 2 = 1 then a(7) := '1'; end if;
			if s mod 3 = 0 then a(8) := '1'; end if;
			if s mod 5 = 0 then a(11) := '1'; end if;
			a(13 downto 12) := std_logic_vector(to_unsigned(s mod 4, 2));
			if s mod 7 = 0 then a(15) := '1'; end if;
			m(i + 3) := a;
		end loop;
		return m;
	end function;

	signal clk : std_logic := '0';
	signal rst_n : std_logic := '0';
	signal cpu_ce, cs_n, wr_n, rd_n : std_logic := '1';
	signal a2 : std_logic_vector(1 downto 0) := "00";
	signal di : std_logic_vector(7 downto 0) := x"00";
	signal vce_ce_n, vce_wr_n : std_logic := '1';
	signal vce_a : std_logic_vector(2 downto 0) := "000";

	signal dck_ce, hs_f, hs_r, vs_f, vs_r : std_logic;
	signal r_a, r_di, r_do, d_a, d_di, d_do : std_logic_vector(15 downto 0);
	signal r_we, d_we : std_logic;
	signal r_vd, d_vd : std_logic_vector(8 downto 0);
	signal r_dout, d_dout : std_logic_vector(7 downto 0);
	signal r_busy_n, d_busy_n : std_logic;

	signal compare_en : boolean := false;
	signal errors, vrr_errors, spr_pix, bg_pix : natural := 0;
	signal frames : natural := 0;
begin
	clk <= not clk after T / 2;

	vce : entity work.huc6260
		port map (
			CLK => clk, RESET_N => rst_n,
			A => vce_a, CE_N => vce_ce_n, WR_N => vce_wr_n, RD_N => '1',
			DI => di, DO => open, COLNO => (others => '0'),
			CLKEN => dck_ce, HSYNC_F => hs_f, HSYNC_R => hs_r,
			VSYNC_F => vs_f, VSYNC_R => vs_r, CLKEN_FS => open,
			RVBL => '1', DCC => open, CR_DBG => open, WR_DBG => open,
			GRID_EN => "00", BORDER_EN => '0', BORDER => '0', GRID => "00",
			R => open, G => open, B => open, BW => open,
			VS_N => open, HS_N => open, HBL => open, VBL => open);

	ref : entity work.huc6270
		generic map (MAX_SPRITES => 16, VRAM_FAST => 1)
		port map (
			CLK => clk, RST_N => rst_n, CLR_MEM => '0',
			CPU_CE => cpu_ce, A => a2, DI => di, DO => r_dout,
			CS_N => cs_n, WR_N => wr_n, RD_N => rd_n, BUSY_N => r_busy_n, IRQ_N => open,
			DCK_CE => dck_ce, HSYNC_F => hs_f, HSYNC_R => hs_r,
			VSYNC_F => vs_f, VSYNC_R => vs_r, VD => r_vd, BORDER => open, GRID => open,
			RAM_A => r_a, RAM_DI => r_di, RAM_DO => r_do, RAM_RD => open, RAM_WE => r_we,
			BG_EN => '1', SPR_EN => '1');

	dut : entity work.huc6270
		generic map (MAX_SPRITES => 16, VRAM_FAST => 0, CAP_DELAY => CAP_DELAY)
		port map (
			CLK => clk, RST_N => rst_n, CLR_MEM => '0',
			CPU_CE => cpu_ce, A => a2, DI => di, DO => d_dout,
			CS_N => cs_n, WR_N => wr_n, RD_N => rd_n, BUSY_N => d_busy_n, IRQ_N => open,
			DCK_CE => dck_ce, HSYNC_F => hs_f, HSYNC_R => hs_r,
			VSYNC_F => vs_f, VSYNC_R => vs_r, VD => d_vd, BORDER => open, GRID => open,
			RAM_A => d_a, RAM_DI => d_di, RAM_DO => d_do, RAM_RD => open, RAM_WE => d_we,
			BG_EN => '1', SPR_EN => '1');

	ref_ram : process (clk)
		variable m : mem_t := init_vram;
	begin
		if rising_edge(clk) then
			r_di <= m(to_integer(unsigned(r_a)));
			if r_we = '1' then m(to_integer(unsigned(r_a))) := r_do; end if;
		end if;
	end process;

	dut_ram : process (clk)
		variable m : mem_t := init_vram;
		variable p : pipe_t := (others => (others => '0'));
	begin
		if rising_edge(clk) then
			p(2 to DUT_LAT) := p(1 to DUT_LAT - 1);
			p(1) := m(to_integer(unsigned(d_a)));
			if d_we = '1' then m(to_integer(unsigned(d_a))) := d_do; end if;
			d_di <= p(DUT_LAT);
		end if;
	end process;

	compare : process (clk)
	begin
		if rising_edge(clk) then
			if vs_f = '1' then frames <= frames + 1; end if;
			if compare_en and dck_ce = '1' then
				if r_vd /= d_vd then
					if errors < 8 then
						report "pixel mismatch ref=" & to_hstring(r_vd) & " dut=" & to_hstring(d_vd);
					end if;
					errors <= errors + 1;
				end if;
				if r_vd(8) = '1' and r_vd(3 downto 0) /= "0000" then spr_pix <= spr_pix + 1; end if;
				if r_vd(8) = '0' and r_vd(3 downto 0) /= "0000" then bg_pix <= bg_pix + 1; end if;
			end if;
		end if;
	end process;

	stim : process
		procedure idle(n : natural) is
		begin
			for k in 1 to n loop wait until falling_edge(clk); end loop;
		end procedure;

		procedure bus_wr(addr : std_logic_vector(1 downto 0); d : std_logic_vector(7 downto 0)) is
		begin
			wait until falling_edge(clk);
			a2 <= addr; di <= d; cs_n <= '0'; wr_n <= '0'; cpu_ce <= '1';
			wait until falling_edge(clk);
			cs_n <= '1'; wr_n <= '1'; cpu_ce <= '0';
			idle(12);
		end procedure;

		procedure wreg(r : natural; v : natural) is
			variable w : std_logic_vector(15 downto 0) := std_logic_vector(to_unsigned(v, 16));
		begin
			bus_wr("00", std_logic_vector(to_unsigned(r, 8)));
			bus_wr("10", w(7 downto 0));
			bus_wr("11", w(15 downto 8));
			idle(200);
		end procedure;

		procedure wait_frames(n : natural) is
			variable f0 : natural;
		begin
			f0 := frames;
			while frames < f0 + n loop wait until rising_edge(clk); end loop;
		end procedure;

		procedure check_vrr(addr : natural; expected : std_logic_vector(15 downto 0); tag : string) is
		begin
			wreg(1, addr);
			idle(400);
			a2 <= "10"; wait for 1 ns;
			if r_dout /= d_dout or r_dout /= expected(7 downto 0) then
				report tag & " VRR low mismatch ref=" & to_hstring(r_dout) & " dut=" & to_hstring(d_dout) &
					" exp=" & to_hstring(expected(7 downto 0));
				vrr_errors <= vrr_errors + 1;
			end if;
			a2 <= "11"; wait for 1 ns;
			if r_dout /= d_dout or r_dout /= expected(15 downto 8) then
				report tag & " VRR high mismatch ref=" & to_hstring(r_dout) & " dut=" & to_hstring(d_dout) &
					" exp=" & to_hstring(expected(15 downto 8));
				vrr_errors <= vrr_errors + 1;
			end if;
			a2 <= "00";
		end procedure;

		procedure run_mode(vce_cr : natural; hsr, hdr : natural; tag : string) is
			variable e0, s0, b0 : natural;
		begin
			wait until falling_edge(clk);
			vce_a <= "000"; di <= std_logic_vector(to_unsigned(vce_cr, 8));
			vce_ce_n <= '0'; vce_wr_n <= '0';
			wait until falling_edge(clk);
			vce_ce_n <= '1'; vce_wr_n <= '1';
			wreg(16#0A#, hsr);
			wreg(16#0B#, hdr);
			wait_frames(2);
			e0 := errors; s0 := spr_pix; b0 := bg_pix;
			compare_en <= true;
			wait_frames(1);
			compare_en <= false;
			wait until rising_edge(clk);
			report tag & ": " & integer'image(errors - e0) & " mismatches, " &
				integer'image(spr_pix - s0) & " sprite px, " & integer'image(bg_pix - b0) & " BG px";
			assert spr_pix - s0 > 10000 and bg_pix - b0 > 10000
				report tag & ": test image did not exercise BG and sprites" severity failure;
		end procedure;
	begin
		idle(20);
		rst_n <= '1';
		idle(20);
		wreg(16#09#, 16#0000#);  -- MWR: 32x32 BAT
		wreg(16#0C#, 16#0F02#);  -- VPR
		wreg(16#0D#, 16#00EF#);  -- VDW
		wreg(16#0E#, 16#0004#);  -- VCR
		wreg(16#07#, 16#0013#);  -- BXR
		wreg(16#08#, 16#0021#);  -- BYR
		wreg(16#0F#, 16#0010#);  -- DCR: SATB DMA every frame
		wreg(16#13#, 16#7F00#);  -- SATB
		wreg(16#05#, 16#00C0#);  -- CR: BG + sprites

		if MODE_SEL = 0 or MODE_SEL = 1 then run_mode(16#00#, 16#0202#, 16#031F#, "5.37 MHz dot clock"); end if;
		if MODE_SEL = 0 or MODE_SEL = 2 then run_mode(16#01#, 16#0202#, 16#031F#, "7.16 MHz dot clock"); end if;
		if MODE_SEL = 0 or MODE_SEL = 3 then run_mode(16#02#, 16#0505#, 16#0F3F#, "10.74 MHz dot clock"); end if;

		if MODE_SEL = 0 or MODE_SEL = 4 then
		-- VRAM-VRAM DMA 0x1000.. -> 0x6000.., then CPU VRR reads.
		wreg(16#10#, 16#1000#);
		wreg(16#11#, 16#6000#);
		wreg(16#12#, 16#003F#);
		wait_frames(1);
		for k in 0 to 7 loop
			check_vrr(16#6000# + k * 9, hash(16#1000# + k * 9), "DMA copy");
			check_vrr(16#2345# + k * 77, hash(16#2345# + k * 77), "VRAM read");
		end loop;

		end if;
		wait until rising_edge(clk);
		if errors + vrr_errors = 0 then
			report "tb_vdc_ddr3_latency PASSED";
		else
			report "tb_vdc_ddr3_latency FAILED: " & integer'image(errors + vrr_errors) & " mismatches" severity error;
		end if;
		stop;
		wait;
	end process;

	watchdog : process
	begin
		wait for 400 ms;
		assert false report "tb_vdc_ddr3_latency timeout" severity failure;
		wait;
	end process;
end architecture;
