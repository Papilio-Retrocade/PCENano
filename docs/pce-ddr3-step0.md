# PC Engine DDR3, step 0 results (simulation and block RAM map)

Branch `feature/ddr3` (PCENano, from `v0.1-retrocade` 4482438). Plan: Papilio-Retrocade/retrocade-ddr3
`docs/pce-ddr3-plan.md` (branch `feature/pce-ddr3-plan`). Jan 1 2027. No board, no synthesis and no build were used.
The only HDL change is a new generic `CAP_DELAY` in `rtl/pce/huc6270.vhd`, default 2, which gives the same netlist behaviour as
before (the SDRAM build does not change).

## 1. Simulation: how late can the VDC capture its VRAM data?

`sim/tb_vdc_ddr3_latency.vhd` is the existing differential test (`tb_vdc_late_capture`: a VDC with a one-clock VRAM against a VDC
with a slow VRAM; every pixel of BG and sprites over one frame, plus VRAM-VRAM DMA and CPU VRAM reads) with three changes: generic
`CAP_DELAY` (clk_sys from the DCK_CE edge to the capture), generic `DUT_LAT` (fixed memory latency in clk_sys from address to data,
the test model presents data exactly that late), and the three dot clocks 5.37, 7.16 and 10.74 MHz. `CAP_DELAY` and the memory
latency go together (`DUT_LAT = CAP_DELAY + 3`). The 28 runs are `sim/run_ddr3_latency_sweep.sh` (ghdl 5, about 30 minutes on 8 cores).

Mismatched pixels against the reference (0 = pass; about 117,000 pixels compared per frame at 10.74 MHz, 74,000 at 7.16, 60,000 at 5.37):

| CAP_DELAY (= latency - 3) | 2 (SDRAM build) | 3 | 4 | 5 | 6 | 7 | 8 |
|---|---|---|---|---|---|---|---|
| address to data, clk_sys | 5 | 6 | 7 | 8 | 9 | 10 | 11 |
| **5.37 MHz** (dot = 8 clk_sys) | pass | pass | pass | pass | pass | pass | 5,239 |
| **7.16 MHz** (dot = 6) | pass | pass | pass | pass | 6,807 | 75,513 | 75,513 |
| **10.74 MHz** (dot = 4) | pass | pass | 12,718 | 121,064 | 121,064 | 121,064 | 121,064 |

- N = 2 passes in all three modes: the new generic does not change the SDRAM behaviour.
- The VDC is pixel-exact as long as the data arrives at most **dot + 2 clk_sys** after the address, which is **10, 8 and 6 clk_sys =
  20, 16 and 12 pclk** for 5.37, 7.16 and 10.74 MHz. One clock more and it fails: the slot identity registers of the VDC (`SLOT_Q`,
  `SPR_CAP_SLOT`, `DMA_CAP`, `CPURD_CAP`, ...) are one slot deep.
- CPU reads of VRAM (VRR) and VRAM-VRAM DMA read the same as the reference for all CAP_DELAY 2 to 8 (the DMA/VRR-only runs,
  mode 4; their expected-value column is not meaningful without a display, the reference-against-DUT column is).
- The memory side has to be a **fixed-latency** port: data is presented exactly L clocks after the address, and the value of the
  next slot must not appear before that. A DDR3 bridge therefore gets the data whenever it is ready and releases it on a counter.

## 2. The DDR3 side against that budget

The DDR3 path from the VDC address to the data (derived from `sdram_nes_ddr3.v` and the PHY's 90 ns read latency, not measured;
step 1 on the board measures it):

| stage | pclk |
|---|---|
| clk_sys bridge register (the raw VDC outputs need a full clk_sys to settle, as in the SDRAM build) | 2 |
| scheduler sees the request, ACT | 1 to 2 |
| ACT to READ | 1 |
| PHY read latency (about 90 ns) | 8 |
| output register | 1 |
| **total, nothing ahead** | **13 to 14** |

| Mode | allowed (pclk) | needed, idle | margin idle | with one access ahead (+8) |
|---|---|---|---|---|
| 5.37 MHz | 20 | 13-14 | **+6** | no (+21 to 22) |
| 7.16 MHz | 16 | 13-14 | **+2** | no |
| 10.74 MHz | 12 | 13-14 | **-1 to -2** | no |

- **5.37 and 7.16 MHz fit for one VDC, if nothing is in front of the VDC request** (ROM cache reads and refresh must be kept out
  of the VDC's window, as the SDRAM build does with `slot_first`). 7.16 MHz has two pclk to spare.
- **10.74 MHz does not fit**: the VDC is pixel-exact only to 12 pclk and the DDR3 needs at least 13. It could only be made to fit
  by removing the bridge register (the raw VDC outputs fail timing in clk_sys) and/or re-aligning the VDC's pixel output by a dot
  at this mode. Not attempted; it would change the VDC, which the plan wanted to leave alone. 10.74 MHz is the 512-pixel mode; few
  games use it. Decision for Jack: accept it as not supported in the DDR3 build?
- **SuperGrafx**: both VDCs fetch in the same dot. With the NES-style scheduler (ACT every 8 pclk) the second VDC's data comes
  8 pclk later: 21 to 22 pclk, which fails even at 5.37 MHz (20). It needs the bank-aware scheduler of the plan (ACT to a
  different bank 1 pclk after the last, READ 2 pclk after its ACT, one command per pclk): the second VDC is then 1 to 2 pclk
  behind the first, 14 to 16 pclk, which fits 5.37 MHz (20) and is **zero margin at 7.16 MHz (16)**. SuperGrafx at 10.74 MHz is out.
  So SuperGrafx is possible only at 5.37 MHz with a margin, and 7.16 MHz is a maybe that only the board can answer.

## 3. Block RAM map of the SDRAM build (46 of 46)

From `impl/gwsynthesis/pce_retrocade_syn_rsc.xml` (the Dec 31 synthesis of `v0.1-retrocade`); the totals match the report (SP 1, SPX9 1,
SDPB 6, SDPX9B 2, DPB 23, DPX9B 1, pROM 3, pROMX9 9).

| Block RAM | BSRAM | What it is |
|---|---|---|
| `u_pce/CORE/RAM` | 16 | work RAM 32 KB (SGX size; a PC Engine only uses 8 KB) |
| `CPU/CORE/MCODE` | 9 | HuC6280 microcode ROM (pROMX9) |
| `VDC0` itself | 3 | arrays in `huc6270.vhd` that were put in block RAM: most likely `REGS` (32 x 16) and `SPR_CACHE` (16 x about 56 bits) |
| `VDC1` itself | 2 | same, for VDC1 |
| VDC0 + VDC1 `SAT` | 2 | sprite attribute tables (1 each) |
| VDC0 + VDC1 `SPR_LINE_BUF0/1` | 4 | sprite line buffers, 2 per VDC (512 x 10 each) |
| `u_companion` (`sysctrl`, `osd`, `loader`, `sd_card/buffer`) | 4 | Companion: 1 each, 3 of them ROM |
| `scandoubler/linebuf_next` | 2 | HDMI line doubler |
| `CPU/PSG/psgmix/VT` | 2 | PSG volume table |
| `VCE/ram` | 1 | palette (512 x 9) |
| `BRM_RAM` | 1 | backup RAM 2 KB |
| total | 46 | |

What the DDR3 build adds: the PHY read FIFO and the controller: 1 (NES bare test and NES build) to 2 (SNES build) BSRAM, and the
SDRAM controller's own storage goes away (it has none in BSRAM: `u_mem` is 31 SSRAM). So **2 blocks have to be found, 4 for margin.**

Where they can come from (none of this was synthesised; every line is a hypothesis to confirm with one synthesis run that
reports the inferred RAMs, for which approval is needed):

| Candidate | Frees | Cost | Risk |
|---|---|---|---|
| VDC `REGS` and `SPR_CACHE` forced to registers or SSRAM (`syn_ramstyle`), both VDCs | up to **5** (3 + 2) | about 100 to 150 logic per VDC (a block of 16 kbit holds about 1 kbit here; 1 kbit of SSRAM is about 16 RAM16 cells, about 60 logic) | low: an attribute, no logic change; the differential test is there |
| Sprite line buffers 0 and 1 of one VDC in one block (address MSB as the buffer number; a write port and a read port are all each buffer uses) | 1 per VDC, **2** | about 30 logic | medium: touches VDC logic; the differential test covers sprites |
| PSG `VT` volume table 2 blocks to logic (ROM16) | 2 | a few hundred logic | low |
| Work RAM 32 KB to 8 KB | 12 | none | **only without SuperGrafx: not allowed by the current approval** |
| Companion ROM buffers | up to 3 | about 100 to 300 logic each | shared with every core: not touched |

**Recommendation:** first `REGS`/`SPR_CACHE` to SSRAM (most blocks for the least work, about 250 logic for up to 5 blocks); if
synthesis shows they are not the 5 blocks, then the line buffer merge for 2 more. Expected logic then about 11,400 to 11,800 (55 to 57%),
CLS about 80%. The DDR3 build is not blocked by block RAM *if* the synthesis confirms the VDC arrays; that one run is the
remaining step-0 question.

## 4. Summary of step 0

- Simulation passes for the SDRAM configuration (no regression) and shows the exact VDC limits: 20, 16 and 12 pclk from address
  to data at 5.37, 7.16 and 10.74 MHz.
- 5.37 and 7.16 MHz fit the DDR3 for one VDC; 10.74 MHz misses by 1 to 2 pclk; SuperGrafx needs the bank-aware scheduler and then
  fits only 5.37 MHz with margin.
- Block RAM: 2 needed; up to 5 are probably in the VDC arrays; one synthesis run (no place and route) confirms.

## 5. Synthesis-only result (Jan 1 2027, Gowin 1.9.11.03, `run syn` of `tools/build_retrocade.tcl`, no place and route, nothing loaded)

Corrects section 3. The baseline synthesis of this branch reproduces the Dec 31 numbers (BSRAM 46, 6,009 registers, 8,369 LUT, 74 SSRAM).

| Variant (only `huc6270.vhd` changed) | BSRAM | Registers | LUT | ALU | SSRAM |
|---|---|---|---|---|---|
| baseline | 46 | 6,009 | 8,369 | 1,130 | 74 |
| `REGS` forced to registers | 46 | 6,009 | 8,369 | 1,130 | 74 |
| `SPR_CACHE` forced to registers | 42 | 8,241 | 9,558 | 1,135 | 66 |
| **`SPR_CACHE` in distributed RAM** (`syn_ramstyle`) | **42** | 5,923 | 8,502 | 1,131 | 114 |

- **The VDC arrays are in block RAM, but only one of them**: the sprite cache `SPR_CACHE` (32 sprites here, `MAX_SPRITES` 32 in the
  core) takes **2 BSRAM per VDC**. `REGS` is not in block RAM (no change). So the "up to 5" of section 3 is **4**, and the one
  block left in VDC0 is something else (VDC0 still shows 1 own BSRAM, VDC1 none).
- **Registers are far too expensive** (+2,232 registers, +1,189 LUT); **distributed RAM is cheap**: **+133 LUT, +1 ALU, +40 SSRAM,
  -86 registers**, about **+175 logic** in total (0.8% of the device).
- The line buffer merge in section 3 is **not possible**: each sprite line buffer uses both ports (write from the sprite pipe,
  read and clear from the output), so two buffers cannot share one block. Dropped.
- Result: **46 -> 42 BSRAM**. The DDR3 controller and PHY need 1 (NES) to 2 (SNES), so **the build would end at 43 to 44 of 46**,
  2 to 3 blocks spare, at about 11,200 to 11,600 logic (54 to 56%) with the DDR3 delta of the NES and SNES builds.
- The attribute is committed in `huc6270.vhd` on this branch. It changes the SDRAM netlist too. **Not verified functionally**:
  a RAM cannot keep the reset-all that the sprite cache has (`SPR_CACHE <= (others => ...)` on reset), which synthesis drops; the
  entries are written during sprite evaluation before they are read, so it should not matter, but it has to be shown with the
  differential simulation (`sim/run_ddr3_latency_sweep.sh`) before a build is trusted. Place and route (timing, fit) is not done.
