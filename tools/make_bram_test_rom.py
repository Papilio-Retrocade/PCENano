#!/usr/bin/env python3
"""Build pce_bramtest.pce: a 256 KB homebrew HuCard that tests the backup RAM.

Written for the Retrocade port (own code, no commercial content, free to share).

What it does on every start (and after every core reset):
  1. maps the I/O page, work RAM and bank $F7 (backup RAM) and unlocks the
     backup RAM by writing bit 7 to $1807 (the CD unit register, as the System Card does);
  2. looks for the magic bytes $5A $A5 at $F7:0000. Not there: writes them and
     sets the boot counter at $F7:0002 to 0. There: adds 1 to the counter;
  3. reads the three bytes back. A mismatch means the RAM did not keep the value;
  4. locks the backup RAM again (read of $1803);
  5. paints the whole screen (VCE colour 0) with a colour for counter & 7:
        red, green, blue, yellow, cyan, magenta, white, orange
     or grey when the read back failed (backup RAM missing / not writable).

So: first start red; every reset or restart that kept the RAM moves one colour on.
A power cycle that loses the RAM starts again at red.

Usage: make_bram_test_rom.py [out.pce]
"""
import sys

COLORS = [0x038, 0x1C0, 0x007, 0x1F8, 0x1C7, 0x03F, 0x1FF, 0x0F8]  # GRB, 3 bits each

code = bytearray()
labels = {}
fixups = []  # (position of the rel byte, label)


def emit(*b):
    code.extend(b)


def label(name):
    labels[name] = len(code)


def branch(op, name):
    emit(op, 0)
    fixups.append((len(code) - 1, name))


def abs_(op, addr):
    emit(op, addr & 0xFF, addr >> 8)


BASE = 0xE000
abs_table = []

emit(0x78)              # sei
emit(0xD4)              # csh (high speed)
emit(0xD8)              # cld
emit(0xA2, 0xFF)        # ldx #$ff
emit(0x9A)              # txs
emit(0xA9, 0xFF, 0x53, 0x01)  # MPR0 = $FF  (I/O, $0000)
emit(0xA9, 0xF8, 0x53, 0x02)  # MPR1 = $F8  (work RAM, $2000)
emit(0xA9, 0xF7, 0x53, 0x04)  # MPR2 = $F7  (backup RAM, $4000)
# VDC set-up as a program normally does (timing, background on, empty VRAM)
abs_(0x9C, 0x0400)      # stz VCE control: 5.37 MHz dot clock
# clear the first 1024 words of VRAM (background map, tile 0): no leftovers from the last game
emit(0x03, 0x00, 0x13, 0x00, 0x23, 0x00)   # MAWR = 0
emit(0x03, 0x02)                            # select VWR
emit(0xA2, 0x04)                            # ldx #4
label("vclr_outer")
emit(0xC2)                                  # cly
label("vclr_inner")
emit(0x13, 0x00, 0x23, 0x00)                # st1 #0, st2 #0  (one word)
emit(0x88)                                  # dey
branch(0xD0, "vclr_inner")
emit(0xCA)                                  # dex
branch(0xD0, "vclr_outer")
for reg, val in ((0x09, 0x0000), (0x0A, 0x0202), (0x0B, 0x031F), (0x0C, 0x0F02),
                 (0x0D, 0x00EF), (0x0E, 0x0004), (0x07, 0x0000), (0x08, 0x0000),
                 (0x05, 0x0080)):
    emit(0x03, reg)             # st0 #reg   select VDC register
    emit(0x13, val & 0xFF)      # st1 #lo
    emit(0x23, val >> 8)        # st2 #hi    (commits the write)
emit(0xA9, 0x80)        # lda #$80
abs_(0x8D, 0x1807)      # sta $1807   unlock backup RAM
# magic check
abs_(0xAD, 0x4000); emit(0xC9, 0x5A); branch(0xD0, "init")
abs_(0xAD, 0x4001); emit(0xC9, 0xA5); branch(0xD0, "init")
abs_(0xEE, 0x4002)      # inc $4002   (counter)
branch(0x80, "verify")
label("init")
emit(0xA9, 0x5A); abs_(0x8D, 0x4000)
emit(0xA9, 0xA5); abs_(0x8D, 0x4001)
emit(0xA9, 0x00); abs_(0x8D, 0x4002)
label("verify")
abs_(0xAD, 0x4000); emit(0xC9, 0x5A); branch(0xD0, "fail")
abs_(0xAD, 0x4001); emit(0xC9, 0xA5); branch(0xD0, "fail")
abs_(0xAD, 0x4002)      # lda counter
emit(0x29, 0x07)        # and #7
emit(0x0A)              # asl
emit(0xA8)              # tay
abs_(0xAD, 0x1803)      # lda $1803   lock backup RAM again
abs_(0x9C, 0x0402); abs_(0x9C, 0x0403)   # stz VCE address = colour 0
abs_(0xB9, 0)           # lda table,y   (address patched below)
tbl_lo = len(code) - 2
abs_(0x8D, 0x0404)      # sta colour low
abs_(0xB9, 0)
tbl_hi = len(code) - 2
abs_(0x8D, 0x0405)      # sta colour high
label("hang")
branch(0x80, "hang")
label("fail")
abs_(0xAD, 0x1803)
abs_(0x9C, 0x0402); abs_(0x9C, 0x0403)
emit(0xA9, 0xDB); abs_(0x8D, 0x0404)   # lda #$db: grey (all channels 3)
abs_(0x9C, 0x0405)
branch(0x80, "hang")
label("table")
for c in COLORS:
    emit(c & 0xFF, c >> 8)

for pos, name in fixups:
    rel = labels[name] - (pos + 1)
    assert -128 <= rel <= 127, name
    code[pos] = rel & 0xFF
t = BASE + labels["table"]
code[tbl_lo], code[tbl_lo + 1] = t & 0xFF, t >> 8
code[tbl_hi], code[tbl_hi + 1] = (t + 1) & 0xFF, (t + 1) >> 8

rom = bytearray([0xFF]) * (256 * 1024)
rom[0:len(code)] = code
for vec in (0x1FF6, 0x1FF8, 0x1FFA, 0x1FFC, 0x1FFE):   # IRQ2, IRQ1, TIMER, NMI, RESET
    rom[vec], rom[vec + 1] = BASE & 0xFF, BASE >> 8
# the interrupt vectors point at the start; interrupts stay masked (sei) anyway

out = sys.argv[1] if len(sys.argv) > 1 else "pce_bramtest.pce"
open(out, "wb").write(rom)
print(f"wrote {out}: {len(rom)} bytes, code {len(code)} bytes")
