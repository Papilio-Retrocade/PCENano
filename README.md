# PC Engine / TurboGrafx-16 for the Sipeed Tang Nano 20K

A PC Engine / SuperGrafx port of the
[mist-devel/TurboGrafx16_FPGA](https://github.com/mist-devel/TurboGrafx16_FPGA)
core to the **Sipeed Tang Nano 20K** (Gowin `GW2AR-LV18QN88C8/I7`). CD-ROM
support is experimental. The board also has SNES and Mega Drive profiles,
a combined NES / Game Boy / Game Boy Color profile, and a **Sega 8-bit**
profile for Master System and Game Gear.

The PicoRV32 firmware boots from SPI flash, browses a FAT-formatted microSD
card on the OSD and loads game images into SDRAM. The USB-UART loader is also
available as a fallback for HuCards. Video uses the HDMI connector; audio uses
the board's speaker/headphone output or HDMI.

```
microSD -> PicoRV32 + OSD -> SDRAM (HuCard / System Card, CD/ADPCM RAM)
USB-UART -----------------> SDRAM (fallback HuCard loader)
SNES or PC Engine GT pad -> HuC6280 / VDC / VCE -> line doubler -> DVI over HDMI
           PSG + CDDA + ADPCM -> I2S -> board audio output
```

---

## 1. What works, what does not

| Feature | Status |
| --- | --- |
| HuCard games up to 4 MiB (incl. the SF2 mapper) | yes |
| HuC6280 CPU, HuC6270 VDC, HuC6260 VCE, PSG | yes |
| 8 KiB work RAM, dual 64 KiB VRAMs, palette RAM | yes; VRAMs in SDRAM, work/palette RAM in block RAM |
| Video output | 640x480-class HDMI/DVI, genlocked line doubler |
| Audio | PSG/CDDA/ADPCM; onboard speaker or HDMI audio |
| Controller | one SNES-style or PC Engine GT pad, 2/6-button modes; S1 resets the console, S2 switches the pad type |
| ROM loading | microSD browser; USB-UART fallback, see section 4 |
| CD-ROM² / Super CD | experimental CUE/BIN, System Card, CDDA, SCSI data and ADPCM |
| Arcade Card | available in CD mode |
| SuperGrafx (second VDC / VPC) | yes (`SGX_SUPPORT = 1`) |
| SNES | yes, `snes` profile, LoROM/HiROM up to 4 MiB (no enhancement chips) |
| Mega Drive / Genesis | yes, `megadrive` profile |
| Master System / Game Gear | `sega8` profile; firmware loader, both console modes and all 24 cartridge boards tested in simulation |
| NES + Game Boy / Game Boy Color | experimental combined `nesgb` profile |
| Game Boy cartridges | ROM-only, MBC1, MBC3 without RTC, and MBC5; ROMs up to 0x3D8000 bytes |
| Game Boy Color | `.gb` and `.gbc`; CGB mode follows header byte 0x143; mid-frame palette changes are approximated |
| Cheats | per-game `.cht` files |
| Backup RAM (BRAM), Populous SRAM | saved per game on microSD at firmware-menu entry (not on power loss) |
| Multitap, mouse, MB128 | not implemented |
| OSD / menu | microSD browser, in-game pause, audio and video settings |

---

## 2. Building

The tested FPGA tool is **Gowin V1.9.11.03 Education**, targeting
`GW2AR-LV18QN88C8/I7`. The PicoRV32 firmware additionally needs an RV32I
bare-metal GCC toolchain; `firmware/build.ps1` finds xPack RISC-V GCC under
`%USERPROFILE%\opt` or via `RISCV_PREFIX`.

From the repository root, build **both** components:

```powershell
& .\firmware\build.ps1
& "G:\Gowin\Gowin_V1.9.11.03_Education_x64\IDE\bin\gw_sh.exe" tools/build.tcl
```

To build the four profile variants, run:

```powershell
& .\tools\build_profiles.ps1 -Profile all
```

The script creates temporary Gowin project/config copies and stores each
profile's bitstream and binary under
`impl/profiles/{sgx,cd,snes,nesgb}/`.
The `all` build selects `sgx` (HuCard, including ordinary PCE games), `cd`
(CD-Rom), `snes`, and experimental `nesgb` (Nintendo 8-bit). Mega Drive
and Sega 8-bit are built separately (see below).
SGX is the default boot profile; Superset is no longer built or offered by
the core selection menu. Each core image fits a 1 MiB flash slot. Core
selection copies the selected image to the boot address, then requests a
reload through the tested GPIO29 connection described below.

The resulting FPGA bitstream is `impl/pnr/PCE_GT_TangNano.fs`. Program it
with the Gowin Programmer or `openFPGALoader`:

```sh
openFPGALoader -b tangnano20k impl/pnr/PCE_GT_TangNano.fs     # volatile
openFPGALoader -b tangnano20k -f impl/pnr/PCE_GT_TangNano.fs  # FPGA flash
```

Flash `firmware/firmware.bin` **separately** into the board SPI flash at
**offset `0x500000`**. The FPGA bitstream alone does not update the firmware.
Do not write the firmware binary at offset zero. On Windows, the Gowin
Programmer can write the binary at this address.

### Core selection from the browser

Browser Options (Select) provides
**Choose core > HuCard / CD-Rom / Nintendo / Nintendo 8-bit / Mega Drive / Sega 8-bit**.
Selecting a different core asks for confirmation, checks the source slot's
profile and size, then erases/programs/verifies the first 1 MiB of flash.
The source slots and the firmware at `0x500000` are not modified.
When `Core ready` appears, A requests an FPGA reload if the GPIO29/TP1
hardware is installed and the rebuilt core supports it. Otherwise use the
TP1 button or switch power off and on. S1 only resets the console and does
not load the newly installed FPGA configuration.

#### FPGA reload after core copy

On the Tang Nano 20K v3923, TP1 is the FPGA `RECONFIG_N` button point; TP2 is
ground. A tested setup connects TP1 to GPIO29 and pulls GPIO29 up to 3.3 V
through a 110 kOhm resistor. The firmware requests a three-second reload pulse
after a core copy has completed and been verified. At `Core ready`, press A to
reload; otherwise use TP1 or power-cycle the board. Never trigger reload or
power off during flash programming. Do not connect TP1 to GPIO26: it is the
PC Engine GT pad D1 input.

Build the firmware, cores and flash images with:

```powershell
& .\firmware\build.ps1
& .\tools\build_profiles.ps1 -Profile all
& .\tools\prepare_core_slots.ps1 -CombinedImage
```

This creates `impl/core-slots/cores_sgx_cd_snes_nesgb.bin`, a 5 MiB image:
SGX boot at `0x000000`, SGX source at `0x100000`, CD-Rom at `0x200000`,
SNES at `0x300000`, and Nintendo 8-bit at `0x400000`.
Program it as raw SPI flash data at `0x000000`, with erase/program/verify
limited to `0x000000..0x4FFFFF`. **Never use Bulk Erase.** The firmware is a
separate file at `0x500000`. Verify programmer readback and power-cycle after
programming.

The Mega Drive core is not part of the combined image. Build it with
`tools/build_profiles.ps1 -Profile megadrive`, then
`tools/prepare_core_slots.ps1 -MegaDriveOnly`, and program
`impl/core-slots/megadrive_slot.bin` as raw SPI flash data at **`0x600000`**,
with erase/program/verify limited to `0x600000..0x6FFFFF`.

To build and test Sega 8-bit **without programming a board**, run:

```powershell
git submodule update --init -- rtl/sega8/smstang
& .\firmware\build.ps1
& .\tools\build_profiles.ps1 -Profile sega8
& .\tools\prepare_core_slots.ps1 -Sega8Only
& .\sim\run_sega8.ps1
```

The standalone image `impl/core-slots/sega8_slot.bin` is for
**`0x700000..0x7FFFFF` only**. Its last 32 bytes are reserved for the slot
manifest, leaving **1,048,544 bytes** for the raw Gowin `.bin`. Neither this
build nor the simulator modifies the combined image or writes to flash.
The Gowin Education build measured **907,418 bytes**, with **141,126 bytes
free** before the manifest and no setup or hold violations.

SPI flash map:

| Offset | Content | File |
| --- | --- | --- |
| `0x000000` | Boot core (SGX by default) | `cores_sgx_cd_snes_nesgb.bin` |
| `0x100000` | HuCard (SGX) slot | `cores_sgx_cd_snes_nesgb.bin` |
| `0x200000` | CD-Rom slot | `cores_sgx_cd_snes_nesgb.bin` |
| `0x300000` | Nintendo (SNES) slot | `cores_sgx_cd_snes_nesgb.bin` |
| `0x400000` | Nintendo 8-bit slot | `cores_sgx_cd_snes_nesgb.bin` |
| `0x500000` | Firmware | `firmware/firmware.bin` |
| `0x600000` | Mega Drive slot | `megadrive_slot.bin` |
| `0x700000` | Sega 8-bit slot (profile 7) | `sega8_slot.bin` |

Launching a HuCard game from CD-Rom offers a switch to HuCard. Launching a CUE
or a `(CD)` directory from HuCard offers a switch to CD-Rom. Accepting writes
the exact game and directory to `/config/core_autorun.dat` on the SD card.
After copying, the requested core starts and loads the selected game. **Do not
interrupt a core copy.** If power is lost during programming, restore the boot
image with an external programmer.




---

## 3. Connections

| Signal | Pin | Note |
| --- | --- | --- |
| 27 MHz clock | 4 | |
| `s1` (button) | 88 | **reset** the console |
| `s2` (button) | 87 | switch the pad type, SNES <-> PC Engine GT |
| `uart_rx` | 70 | from the on-board BL616 USB-serial bridge |
| `uart_tx` | 69 | firmware messages at 115200 baud (PCE profiles) |
| `led[1:0]` | 16,15 | status, active low |
| HDMI TMDS clk ± | 33 / 34 | |
| HDMI TMDS d0/d1/d2 ± | 35/36, 37/38, 39/40 | |
| `pa_en`, `hp_din`, `hp_ws`, `hp_bck` | 51, 54, 55, 56 | on-board I2S amplifier |
| `pad_clk` | 27 | SNES pad CLOCK / GT pad SEL |
| `pad_latch` | 28 | SNES pad LATCH / GT pad CLR |
| `pad_data[0]` | 25 | SNES pad DATA / GT pad D0 (pulled up on chip) |
| `pad_data[3:1]` | 31, 30, 26 | GT pad D3, D2, D1 (pulled up on chip) |

### LEDs

| LED | Meaning |
| --- | --- |
| 0 | PLLs locked and SDRAM initialised |
| 1 | a ROM is loaded and the console is running |

### Game pad

One pad is connected at a time, either a **SNES controller** or a **PC Engine
GT pad**, on the same GPIO pins (3.3 V only — do not feed the pad 5 V and then
drive its outputs back into the FPGA):

```
   SNES pad                     PC Engine GT pad
   pad VCC   ->  3V3            VCC ->  3V3
   pad GND   ->  GND            GND ->  GND
   pad CLOCK ->  pin 27         SEL ->  pin 27
   pad LATCH ->  pin 28         CLR ->  pin 28
   pad DATA  ->  pin 25         D0  ->  pin 25   D1 -> pin 26
                                D2  ->  pin 30   D3 -> pin 31
```

Board button **S2** switches between the two pad types; the OSD briefly shows
`Controller: SNES` or `Controller: PC Engine`. The choice is saved as
`controller=snes` or `controller=pce` in `/config/system.cfg`, shared by every
core, so it is restored after a core switch or a power cycle. The default is
SNES.

Mapping:

| SNES | PC Engine GT | PC Engine |
| --- | --- | --- |
| D-pad | D-pad | D-pad |
| A or X | I | button I |
| B or Y | II | button II |
| Select | Select | SELECT |
| Start | Run | RUN |

The firmware menus treat GT I/II/Run as SNES A/B/Start. On the other cores,
GT I/II act as NES/Game Boy A/B, SNES A/B, Sega 8-bit buttons 2/1 and
Mega Drive C/B (Mega Drive A, X/Y/Z and the 6-button PC Engine modes need the
SNES pad).

Board button **S1** resets the console (the loaded ROM stays in SDRAM).

If no pad is connected, the data inputs idle high and no button is reported;
the console can still be reset with S1.

In the firmware browser, Up/Down select a file, Left/Right change pages, A
opens a directory or loads a `.pce`, `.sgx` or `.cue`, and B goes to the parent
directory. A folder ending in `(CD)` automatically opens its first CUE file.
At startup the browser opens the core's default folder when it exists:
`/pce` for HuCard, `/pcecd` for CD-ROM, `/snes` for Nintendo (SNES) and
`/megadrive` for Mega Drive and `/sms` for Sega 8-bit;
otherwise it starts at the card root. B still goes up to the root.
The SuperGrafx profile can also load standard `.pce` HuCard games.
During a game, Select+Start opens the firmware pause menu (Resume, Reset,
Return to browser, gamepad mode and video/audio settings). Hold Select for
500 ms before using Select+Up/Down for zoom or Select+Left/Right for scanlines.
The game's own RUN/Start button does not pause CD music on its own.

---

## 4. Loading a ROM

**Sega 8-bit:** Select a raw cartridge (up to 4 MiB) anywhere on the SD card.
The filename extension, not a header guess, selects the machine: `.sms` boots
Master System; `.gg` boots Game Gear with its 12-bit palette and centered
160x144 LCD window. Extensions are case-insensitive. On the SNES pad, B/Y
is button 1, A/X is button 2 (GT pad: II and I), and Start/Run is SMS Pause
or Game Gear Start.
Select+Start opens the firmware menu. NTSC only; cartridge RAM and EEPROM
are volatile. The firmware picks the cartridge board (Sega, Codemasters,
Korean, multi-carts, EEPROM and the other 20 boards) from the image's CRC32,
then from MAME's code heuristic. Rename `.bin` SMS or Mark III dumps to `.sms`.
See the [machine notes](rtl/sega8/README.md) for mapper and audio support.

The standalone test above generates two original Z80 cartridges in
`sim/gen/sega8/` and runs them through the board RTL using Icarus Verilog
14 and Python 3. Their backdrops change color on SMS Pause (NMI) or GG
Start (port `$00`); the test checks the palette, LCD bounds and HDMI pixels.
It then runs one generated cartridge per board on the Z80: each writes the
board's registers and checks every ROM page, cartridge RAM and EEPROM byte it
reads against MAME and Genesis Plus GX behavior.

Insert a FAT16/FAT32/exFAT microSD card with `.pce` HuCard images, `.sgx`
SuperGrafx images or `.cue` files and their referenced BIN tracks. The
firmware mounts the card, presents the OSD browser and streams the selected
HuCard into SDRAM. Selecting a CUE loads the System Card and enables the CD
unit; selecting a folder ending in `(CD)` looks for its first CUE file.

CD boot requires a System Card image at `/config/syscard.pce` (also accepted:
`systemcard.pce` or `system_card.pce`). The CD reader supports quoted filenames
and MODE1/2048, MODE1/2352 and MODE2/2352 data tracks; CDDA uses raw 2352-byte
audio sectors. CHD images are not supported.

The board's USB serial port remains a fallback for HuCards, even without a
microSD card. This path uses `tools/pce_send.py` and does not provide the OSD
browser's per-game save handling:

```
pip install pyserial
python tools/pce_send.py COM7 game.pce
```

(`/dev/ttyUSB0`, `/dev/ttyACM0`, … on Linux/macOS.)

The console is held in reset while the transfer runs and starts automatically
when it finishes. Sending another image at any time replaces the current one.

When using the microSD browser, the 2 KiB backup RAM is stored in
`/saves/<game>.brm`. Populous's 32 KiB SRAM uses `/saves/<game>.pop`. The game
image extension is omitted: for `game.cue`, for example, the BRAM file is
`game.brm`. Existing saves that include the image extension are still restored
as a fallback. Saves are written when the **firmware pause menu** opens. In-game
pause and power-off do not trigger a save. Keep the SD card inserted and open
the firmware menu before switching power off.

Global video and audio settings live in `/config/video.cfg` and
`/config/audio.cfg`; its `output` value selects the onboard speaker (`0`, default)
or HDMI (`1`). The current game's pad mode lives in `/config/<game>.cfg`,
without the image extension; the previous name remains a read fallback.
`pad_mode` values are `0` (2 buttons), `1` (standard 6 buttons), and `2`
(6-button SF2 layout). Recognized Street Fighter II/SF2 filenames default to
mode 2 when no `pad_mode` is saved. Standard six-button mode keeps the existing
mapping. In SF2 mode, SNES A/B/X/Y/L/R map to PCE II/III/V/IV/VI/I
respectively. A saved per-game setting still overrides the default; the
in-game Gamepad option cycles through all three modes.

On the Mega Drive core, the same pause-menu Gamepad option selects `3 buttons`
(`pad_mode=0`), `6 buttons` (`1`, the default) or `SF2` (`2`). The standard
mapping is SNES B/A/Y = MD B/C/A, X/L/R = MD X/Y/Z and Select = Mode. In SF2
mode, SNES Y/X/L map to MD X/Y/Z (punches) and B/A/R to MD A/B/C (kicks).
Choose 3 buttons for the rare games that misbehave with a 6-button pad.

Browser **Options** also provides a sprite limit of 16 or 32 per scanline,
saved in `/config/system.cfg`; it is intentionally not exposed in the in-game
pause menu. The Tang Nano wrapper keeps the VDC `SP64` fetch mode disabled.

### Physical GT HuCard slot

On the PCE-family bitstreams, **Select → Options → HuCard auto** controls
physical-card detection at boot. **Only the HuCard (SGX) core launches the
cartridge.** Detection defaults to **On**, including
with an old or missing `/config/system.cfg` (`hucard_auto=0` disables it).
On CD-ROM, plain PCE and the legacy combined core, a detected cartridge
adds its tentative title (or **HuCard inconnue**) and directions to the normal
file browser. No acknowledgement is required. These cores sample the prefix
and address mirrors only: no bank write, full CRC, ROM load or automatic
core switch. To play, choose **Select → Options → Choose core → HuCard**.
The newly selected SGX core then checks the slot for itself.

The firmware still mounts the microSD for settings and saves. A pending
SD game takes precedence even if its load fails. Returning to the browser
does not probe again. There is no hot-swap: insert/remove cards with power off.

The GT slot uses `SER=73`, `CLK=74`, `RCLK=77`, `LD=48`, `QH=41` (3.3 V;
QH pulled up). Leave pin 42 and the Tang RGB panel connector unused. The FPGA
latches 24 ones before any ROM access, even if detection is off; non-PCE
profiles (SNES, NES/GB, Mega Drive and Master System/Game Gear) only perform
this safe latch; they do not detect or announce a cartridge. A disconnected ribbon leaves QH high;
a connected 165 shifts in zeros. An empty socket reads `FF` on the data bus.
Neither absence displays an error. Because the 595 output enables are hardwired,
software cannot control the pins **before the first latch**.

The loader identifies candidates by the first 8 KiB and mirrored address
windows, displays the candidate title and progress, and confirms the revision
with the **full CRC32** before opening cheats, controller settings or saves.
The 412-entry table is compiled into firmware; no title file belongs on the
SD. `tools/pce_fingerprints.py` regenerates `tools/hucard_fingerprints_8k.csv`
from a supplied No-Intro DAT and local images (`--exclude "Virtual Console"`).
No game data is included. A recognized prefix can correct reversed TurboChip
data; otherwise the reader keeps the observed bit order. If the full CRC
doesn't match, the OSD shows **HuCard inconnue**, the size and CRC, and the
game launches as `HUCARD_<CRC32>`. Repeated contents can be indistinguishable
from address mirrors; only standard layouts and the SF2 mapper are supported.

At 43.2 MHz the simulated reader takes 102 system clocks per byte (10.8 MHz
shift clock). Estimated **copy only**, without SDRAM stalls, startup/SD,
identification or OSD overhead: 128/256/384/512/768/1024/2560 KiB take
0.31/0.62/0.93/1.24/1.86/2.48/6.19 seconds respectively. The 16/32/64 KiB
cards are expanded to the core's smallest mirrored window (128 KiB), so also
budget 0.31 seconds for their copy. These are simulation estimates, not
measurements on a manufactured slot.

### User cheat files

Place a cheat file beside the SD card's hidden `cheats` directory, using the
loaded image type and the image basename without its final extension:

| Image | Cheat file |
| --- | --- |
| HuCard `.pce` | `/cheats/pce/<game>.cht` |
| SuperGrafx `.sgx` | `/cheats/sgx/<game>.cht` |
| CD `.cue` | `/cheats/cd/<game>.cht` |

Use numbered descriptions, codes, and enable flags. For example:

```ini
cheats = 2
cheat0_desc = "Infinite Time"
cheat0_code = "1f0dbc:99"
cheat0_enable = false
cheat1_desc = "P1 Infinite Health"
cheat1_code = "1f1410:b0+1f1424:b0"
cheat1_enable = false
```

The pause-menu Cheats entry opens the list; A toggles a group and B returns.
Enabled cheats are saved per game. Compatibility varies by game.

For USB-UART loading, send an unmodified `.pce` image:

```sh
pip install pyserial
python tools/pce_send.py COM7 game.pce
```

---

## 5. Video and audio

Video is output at 640x480-class resolution over HDMI/DVI. The browser and games
run close to 60 Hz; the exact refresh may vary slightly by game.

Choose **Options > Audio Settings > Output** to switch between the onboard
speaker and HDMI audio. Speaker is the default. The selected output is retained
when returning from a game to the browser.

CD games support CD audio and ADPCM. CD-ROM support remains experimental.

---

## 6. Development

RTL sources are grouped by core: `rtl/pce/` contains the PC Engine /
SuperGrafx core, including `HUC6280/`, `cd/` and memory initialisation files;
`rtl/snestang/` contains the SNES core and `rtl/mdtang/` the Mega Drive core.
Board integration remains in
`rtl/tang/`, with both `top_tang_nano20k*.v` wrappers directly under `rtl/`.
The main Gowin project references these paths; profile projects are generated
from it by `tools/build_profiles.ps1`.

Resource use in the latest successfully placed Gowin builds:

| Profile | Logic (Total) | LUT | Registers | BSRAM |
| --- | ---: | ---: | ---: | ---: |
| SGX | 14,259 / 20,736 (69%) | 10,863 | 7,380 / 15,915 (47%) | 43 / 46 (94%) |
| CD | 16,273 / 20,736 (79%) | 12,680 | 7,731 / 15,915 (49%) | 41 / 46 (90%) |
| SNES | 20,415 / 20,736 (99%) | 16,996 | 7,196 / 15,915 (46%) | 46 / 46 (100%) |
| Nintendo 8-bit (NES + GB/GBC) | 18,119 / 20,736 (88%) | 15,588 | 7,397 / 15,915 (47%) | 46 / 46 (100%) |
| Mega Drive | 19,593 / 20,736 (95%) | 13,915 | 10,271 / 15,915 (65%) | 46 / 46 (100%) |
| Sega 8-bit | 10,003 / 20,736 (49%) | 8,695 | 3,775 / 15,915 (24%) | 32 / 46 (70%) |

The SGX and CD figures include the VRAM, ROM and CD RAM changes below.

#### SDRAM-backed VDC, HuCard ROM and CD RAM (SGX and CD profiles)

On the SGX and CD profiles, VRAM is in SDRAM. A VRAM read result arrives
about 5 `CLK` after the address (`VRAM_FAST = 0`). The PCE profile keeps
VRAM in BSRAM (`VRAM_FAST = 1`), and the changes below do not affect it.

- `huc6270.vhd` captures every VRAM read in the slot `CAP_CE`, two `CLK`
  after the next dot. Background fetches already worked this way. With
  `VRAM_FAST = 0`, the following reads now do too:
  - sprite pattern fetches, with their tile metadata;
  - SATB DMA writes to the SAT;
  - CPU `VRR` reads;
  - VRAM-to-VRAM DMA reads.

  These reads used to take data from the previous slot, which caused sprite
  and DMA corruption.
- `pce_sdram_ctrl_3ch.v` handles VDC addresses with bit 15 set (beyond the
  32K-word VRAM) as a flag carried with the request:
  - reads return zero;
  - writes are dropped.

  Before, such an access could zero or corrupt the result of another slot.
- The HuCard ROM port has a cache of eight 32-bit lines and prefetches the
  next line. Sequential CPU reads take about 2 `CLK` per byte instead of
  7, so games no longer stall the CPU on every ROM fetch. Loader writes and
  every reload (`ld_active`) invalidate the cache, including a fill already
  in progress.
- On the CD profile, the CD-ROM² scratch RAM and the Arcade Card RAM sit
  behind a direct-mapped cache in front of SDRAM. Real hardware uses SRAM,
  so the controller hides the SDRAM round trip:
  - CPU writes are posted to a two-entry queue. The CPU waits only when
    both entries are taken.
  - A read miss also fetches the next 32-bit word ahead. Using that word
    fetches the next one, so code and sequential data (`TII` copies) run
    without wait states after the first miss.
  - Consecutive writes that keep the write strobe high (stack pushes) are
    each recorded. Before, only the first one was.
  - Queued CPU writes reach SDRAM before any PicoRV32 access. Firmware
    writes into the CD RAM window invalidate the cache and the read-ahead.

  In `tb_cdram_stream`, 64 sequential reads now wait once instead of 16
  times. A write no longer waits (it used to cost 6 to 17 `CLK`). A
  64-byte copy waits 16 `CLK` instead of 902.

Run the available simulations from the repository root:

```powershell
& .\sim\run.ps1
& .\sim\run_megadrive_probe.ps1
```

`run.ps1` includes three tests for these fixes:

- `tb_rom_cache`: ROM cache coherency and throughput, and VDC bit-15 isolation.
- `tb_cdram_stream`: CD RAM coherency under HuC6280 bus timing with competing
  PicoRV32 and ADPCM traffic (random and directed), and CPU wait states.
- `tb_vdc_late_capture` (GHDL): compares a `VRAM_FAST = 0` VDC on 5-`CLK`
  VRAM with a `VRAM_FAST = 1` reference at 5.37 and 10.7 MHz dot clocks
  (about seven minutes). It checks
  pixels, `VRR` reads and VRAM DMA. `sim/gowin_dp_sim.vhd` provides
  behavioural models of the Gowin DPB IP cores for this test.

---

## 7. Credits and licences

* PC Engine core: **mist-devel/TurboGrafx16_FPGA** (Gregory Estrade, Alexey
  Melnikov / Sorgelig, Alastair M. Robinson and contributors) — GPL. All
  original headers are preserved.
* `rtl/tang/sdram.v`: **nand2mario**, taken from
  [sipeed/TangNano-20K-example](https://github.com/sipeed/TangNano-20K-example)
  (`nestang/src/sdram.v`), GPLv3.
* NES core: selected sources from
  [nand2mario/nestang](https://github.com/nand2mario/nestang), GPLv3; the
  upstream license is preserved under `rtl/nestang/`.
* Mega Drive core: console RTL from
  [nand2mario/mdtang](https://github.com/nand2mario/mdtang), derived from
  Genesis-MiSTer; original headers and licenses are preserved in `rtl/mdtang/`.
* Sega 8-bit: CPU, VDP, I/O and PSG from
  [nand2mario/smstang](https://github.com/nand2mario/smstang), pinned as a
  submodule. The build does not use the upstream board top, BIOS or test ROM.
* Game Boy / Game Boy Color core: GBCandy Nano by kuangyl0212 (GPLv3, derived
  from VerilogBoy by Wenting Zhang), ported under `rtl/gbc/` with its license.
  The former DMG-only VerilogBoy sources remain under `rtl/gb/` (OHDL-1.0).
* rPLL / CLKDIV / `OSER10` / `ELVDS_OBUF` usage follows the Sipeed Tang Nano 20K
  examples and NESTang (GPLv3).
* HDMI audio packet scheduling follows HDMI 1.4a packet organization and was
  informed by NESTang's GPLv3 HDMI2 transmitter by Sameer Puri.
* The TMDS encoder implements the encoding algorithm published in the DVI 1.0
  specification.
* Everything else under `rtl/tang/`, `constraints/` and `tools/` was written for
  this port and is released under the same terms as the core it is part of.

## 8. Support

* Tips are welcome : https://ko-fi.com/tawyy

---

## Papilio Retrocade

The `retrocade` build runs the same core on the Papilio Retrocade (Tang Primer 20K plus ESP32-S3 running
FPGA-Companion). Build with `gw_sh tools/build_retrocade.tcl`; the bitstream is `impl/pnr/pce_retrocade.bin`.
Load it with the Papilio Loader. Games (`.pce`, `.sgx`) come from the SD card through the Companion menu;
the menu starts in `/roms/pce` when the Companion supports the `dir` attribute (FPGA-Companion after v2.2.11).

Known limits: backup RAM lasts until power-off or a bitstream reload (no SD save yet); the "32 sprites per line"
setting has no visible effect; CD-ROM is not included; pad modes were not tested with a physical pad.

### Retrocade: Game Gear / Master System (Sega 8-bit)

Branch `retrocade-sega8`. Build with `gw_sh tools/build_retrocade_sega8.tcl`; the bitstream is
`impl/pnr/sega8_retrocade.bin`. Top: `rtl/retrocade/top_retrocade_sega8.sv`, pin check: `tools/check_pins.py`
(papilio-works) reports all 54 ports constrained.

Status: bench-tested from SRAM with real games (Columns, Micro Machines, Defenders of Oasis on Game Gear; the
homebrew Cross Horde and Sudoku) and a flash boot after OTA. The menu offers Game Gear cartridge (`.gg`),
Master System cartridge (`.sms .sg .bin`), Board (auto or one of 26 mappers), GG zoom (LCD 3x or full frame),
Scanlines, Volume and Reset. Set the Board, then press Reset, if a game needs it; Codemasters carts are
detected automatically and a 512-byte copier header is skipped.

Controls (USB/Bluetooth pad through the Companion): A is button 1, B or Y is button 2, Start (the Menu
button of an Xbox pad) is Game Gear Start and Master System Pause; X also acts as Start.

Resources (Retrocade build): logic 9,020 / 20,736 (44 %), BSRAM 46 / 46, 16-bit SDRAM single channel read
path at 26.87 MHz with the chip clock at 180 degrees. Timing: 0 setup and 0 hold violations; the OSER10
reset is a documented false path in `constraints/retrocade/sega8.sdc` (per-serialiser reset synchronisers).
Saves: cartridge RAM lives in block RAM, so it survives a console reset but not power-off; a new cartridge
load clears cartridge RAM and EEPROM.
Known limits: no SD saves, NTSC only, no FM sound, no SG-1000, no PAL, no link cable. Full frame zoom
stretches the 160x144 picture wide. The Micro Machines title screen scroll looks odd and was not compared
with a reference emulator. Not bench-tested: Pause on an SMS game, Game Gear stereo by ear, SMS-mode Game
Gear, Defenders of Oasis save surviving Reset, power-cycle boot from flash.

Licence: the combined core is GPL-3.0 because of JT89 (GPL-3.0). The T80 BSD-style notice is kept in its
source. The VDP files carry no licence header, the same as upstream smstang. Sources: nand2mario/smstang
(T80, VDP, JT89, glue), dsayphen/PCEGT_TangNano (`sega8_machine`, mappers, EEPROM), Till Harbaum's
FPGA-Companion and MiSTle for the Companion link. No game ROMs are included.
