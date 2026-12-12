"""Regenerate QR block tables and the Unicode-to-Shift-JIS Kanji mapping."""
import ast
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
rev = "c958ac51041445e0ba03ddfa9487d48846f948a5"
if subprocess.check_output(["git","-C", root,"rev-parse","HEAD"], text=True).strip() != rev:
    raise ValueError("unexpected OpenTUI revision")
source = (root / "packages/qrcode/src/lib/qrcode.ts").read_text()
with open("src/canopy/internal/qr/data.nim","w") as out:
    print("## Generated from OpenTUI qrcode.ts at",rev,"(MIT) and Python shift_jis.",file=out)
    for field, key in [("ECC_CODEWORDS_PER_BLOCK","eccSize"),("NUM_ERROR_CORRECTION_BLOCKS","blockCount")]:
        start = source.index("= [",source.index(field))+2
        table = ast.literal_eval(source[start:source.index("\n  ]",start)+4])
        print("const "+key+"* = [",file=out)
        for row in table:
            assert len(row)==41
            print("  "+str(row)+",",file=out)
        print("]",file=out)
    print("const kanjiMap* = [",file=out)
    for value in range(0x10000):
        try:
            b = chr(value).encode("shift_jis")
        except UnicodeEncodeError:
            continue
        if len(b) != 2: continue
        sjis = int.from_bytes(b,"big")
        if 0x8140 <= sjis <= 0x9ffc: sjis -= 0x8140
        elif 0xe040 <= sjis <= 0xebbf: sjis -= 0xc140
        else: continue
        print(f"  ({value},{(sjis >> 8)*192+(sjis & 255)}),",file=out)
    print("]",file=out)
