#!/usr/bin/env python3
"""Build pce_spritetest.pce: a 256 KB homebrew HuCard with 24 sprites on one line.

Own code, no commercial content, free to share. It tests the "Sprites: 16 / 32 per line"
menu setting of the Retrocade port: the PC Engine draws at most 16 sprites per scanline.
The ROM puts 24 sprites (16x16, solid, alternating white and red, 8 pixels apart,
lowest number on top) on the same lines. With the limit at 16 the bar of alternating
bands is 16*8+8 = 136 pixels wide; with 32 it is 24*8+8 = 200 pixels wide.

Usage: make_sprite_test_rom.py [out.pce]
"""
import sys

code = bytearray()


def emit(*b):
    code.extend(b)


def vdc(reg, val):
    emit(0x03, reg, 0x13, val & 0xFF, 0x23, val >> 8)   # st0 reg, st1 lo, st2 hi


def vram_word(v):
    emit(0x13, v & 0xFF, 0x23, v >> 8)                    # st1 lo, st2 hi  (writes VWR, address +1)


def vce_colour(index, grb):
    emit(0xA9, index & 0xFF, 0x8D, 0x02, 0x04)            # VCE address low
    emit(0xA9, index >> 8, 0x8D, 0x03, 0x04)              # VCE address high
    emit(0xA9, grb & 0xFF, 0x8D, 0x04, 0x04)              # colour low
    emit(0xA9, grb >> 8, 0x8D, 0x05, 0x04)                # colour high


emit(0x78, 0xD4, 0xD8, 0xA2, 0xFF, 0x9A)                  # sei, csh, cld, ldx #$ff, txs
emit(0xA9, 0xFF, 0x53, 0x01)                              # MPR0 = $FF (I/O)
emit(0xA9, 0xF8, 0x53, 0x02)                              # MPR1 = $F8 (work RAM)
emit(0x9C, 0x00, 0x04)                                    # VCE control: 5.37 MHz
vce_colour(0x000, 0x001)                                  # background: dark blue
vce_colour(0x101, 0x1FF)                                  # sprite palette 0, colour 1: white
vce_colour(0x111, 0x038)                                  # sprite palette 1, colour 1: red

vdc(0x00, 0x0000)                                         # MAWR = 0
emit(0x03, 0x02)                                          # select VWR
emit(0xA2, 0x04)                                          # ldx #4
outer = len(code)
emit(0xC2)                                                # cly
inner = len(code)
emit(0x13, 0x00, 0x23, 0x00, 0x88)                        # one empty word, dey
emit(0xD0, (inner - (len(code) + 2)) & 0xFF)              # bne inner
emit(0xCA)                                                # dex
emit(0xD0, (outer - (len(code) + 2)) & 0xFF)              # bne outer

vdc(0x00, 0x4000)                                         # sprite pattern at VRAM $4000
emit(0x03, 0x02)
for row in range(16):
    vram_word(0xFFFF)                                     # plane 0: solid colour 1
for _ in range(48):
    vram_word(0x0000)                                     # planes 1-3 empty

vdc(0x00, 0x7F00)                                         # sprite attribute table at $7F00
emit(0x03, 0x02)
for i in range(24):
    vram_word(164)                                        # Y  (screen line 100 + 64)
    vram_word(32 + 40 + 8 * i)                            # X
    vram_word(0x4000 >> 5)                                # pattern
    vram_word(0x0080 | (i & 1))                           # priority above BG, palette i&1, 16x16

for reg, val in ((0x09, 0x0000), (0x0A, 0x0202), (0x0B, 0x031F), (0x0C, 0x0F02),
                 (0x0D, 0x00EF), (0x0E, 0x0004), (0x07, 0x0000), (0x08, 0x0000),
                 (0x0F, 0x0010),                          # DCR: sprite table copied every frame
                 (0x13, 0x7F00),                          # DVSSR: sprite table address, starts the copy
                 (0x05, 0x00C0)):                         # CR: background and sprites on
    vdc(reg, val)
emit(0x80, 0xFE)                                          # bra *

rom = bytearray([0xFF]) * (256 * 1024)
rom[0:len(code)] = code
for vec in (0x1FF6, 0x1FF8, 0x1FFA, 0x1FFC, 0x1FFE):
    rom[vec], rom[vec + 1] = 0x00, 0xE0
out = sys.argv[1] if len(sys.argv) > 1 else "pce_spritetest.pce"
open(out, "wb").write(rom)
print(f"wrote {out}: {len(rom)} bytes, code {len(code)} bytes")
