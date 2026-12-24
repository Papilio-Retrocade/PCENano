"""Icarus 13 (devel) workaround for the Sega 8-bit Retrocade simulations.

Writes the smstang sources that the Retrocade core uses to <outdir>, with the two edits that
make this Icarus elaborate them (neither changes behaviour; the submodule itself is not touched):
  * vdp_sprites.v: the unpacked array assignment, as in rtl/sega8/prepare_iverilog.py;
  * jt89.v: `cen_16` is declared after its first use (Icarus 13 rejects the forward reference),
    so the declaration moves in front of the first use.
Prints the path of a file list with the sources of the machine (no board, no iosys).
"""
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
out = Path(sys.argv[1]).resolve()
out.mkdir(parents=True, exist_ok=True)
files = (root / "rtl/sega8/sources.f").read_text().splitlines()

def patched(name, edit):
    src = root / "rtl/sega8/smstang/src" / name
    text = edit(src.read_text(encoding="utf-8"))
    dst = out / Path(name).name
    dst.write_text(text, encoding="utf-8")
    return dst.relative_to(root).as_posix() if root in dst.parents else dst.as_posix()

def sprites(t):
    old = "enable <= '{(MAX_SPPL+1){1'b0}};"
    assert t.count(old) == 1
    return t.replace(old, "for (integer j=0; j<=MAX_SPPL; j=j+1) enable[j] <= 1'b0;")

def jt89(t):
    decl = "(* direct_enable = 1 *) reg cen_16;"
    assert t.count(decl) == 1
    t = t.replace(decl, "")
    marker = "jt89_mixer mix("
    assert t.count(marker) == 1
    return t.replace(marker, decl + "\n" + marker)

repl = {"vdp_sprites.v": patched("vdp_sprites.v", sprites), "jt89/jt89.v": patched("jt89/jt89.v", jt89)}
res = []
for f in files:
    if f.endswith("/vdp_sprites.v"): res.append(repl["vdp_sprites.v"])
    elif f.endswith("/jt89/jt89.v"): res.append(repl["jt89/jt89.v"])
    else: res.append(f)
lst = out / "machine.f"
lst.write_text("\n".join(res) + "\n")
print(lst)
