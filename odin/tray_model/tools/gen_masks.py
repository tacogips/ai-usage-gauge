#!/usr/bin/env python3
"""Offline generator of the immutable 36x36 solid alpha masks.

    python3 -B odin/tray_model/tools/gen_masks.py --write   # rewrite masks.gen.odin
    python3 -B odin/tray_model/tools/gen_masks.py --check   # compare, exit 1 on drift

Standard library only. It reads git blobs at the frozen reference commit
(`git show <commit>:<path>`): the PNG templates are decoded with zlib and the
PNG row filters, then cropped at alpha > 5 and averaged 4x4 exactly as
`png_art` in tray_icons.rs does. The Gemini, Kiro and Muse outlines use the
move/line/cubic/close coordinates of `gemini_art`, `kiro_art` and `muse_art`.

The integer path rasterizer evaluates the pinned coordinates on a quarter
pixel grid. A separate one-time capture from the original Rust implementation
pins every alpha byte, including antialiased boundaries.
"""
import hashlib
import json
from scan import read_path, rasterize
import struct
import subprocess
import sys
import zlib
from pathlib import Path

COMMIT = "163980da7b7c6e8ac473dd12a56a056b564994a3"
N = 36
OUT = Path(__file__).resolve().parent.parent / "masks.gen.odin"

PNG_PATHS = {
    "CLAUDE": "crates/ai-usage-app/assets/claude-template.png",
    "CODEX": "crates/ai-usage-app/assets/chatgpt-template.png",
}

def git_blob(path: str) -> bytes:
    return subprocess.run(
        ["git", "show", f"{COMMIT}:{path}"], check=True, capture_output=True
    ).stdout


def decode_png_alpha(data: bytes):
    """Return (width, height, alpha rows) of an 8-bit PNG; stdlib only."""
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    pos = 8
    idat = b""
    plte = None
    trns = None
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos:pos + 4])
        kind = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            w, h, depth, ctype, comp, filt, interlace = struct.unpack(">IIBBBBB", body)
            assert depth in (8, 16) and interlace == 0 and comp == 0 and filt == 0, "unsupported PNG"
        elif kind == b"PLTE":
            plte = body
        elif kind == b"tRNS":
            trns = body
        elif kind == b"IDAT":
            idat += body
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ctype]
    bpp = channels * depth // 8
    stride = w * bpp
    raw = zlib.decompress(idat)
    rows = []
    prev = bytearray(stride)
    p = 0
    for _ in range(h):
        ft = raw[p]
        line = bytearray(raw[p + 1:p + 1 + stride])
        p += 1 + stride
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            if ft == 1:
                line[i] = (line[i] + a) & 255
            elif ft == 2:
                line[i] = (line[i] + b) & 255
            elif ft == 3:
                line[i] = (line[i] + ((a + b) >> 1)) & 255
            elif ft == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pr = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 255
            else:
                assert ft == 0
        rows.append(line)
        prev = line
    alpha = []
    for line in rows:
        out = []
        for x in range(w):
            px = line[x * bpp:(x + 1) * bpp]
            if ctype == 6:
                out.append(px[3] if depth == 8 else px[6])
            elif ctype == 4:
                out.append(px[1] if depth == 8 else px[2])
            elif ctype == 3:
                out.append(trns[px[0]] if trns and px[0] < len(trns) else 255)
            else:
                out.append(255)
        alpha.append(out)
    return w, h, alpha


def png_mask(data: bytes):
    w, h, a = decode_png_alpha(data)
    x0, y0, x1, y1 = w, h, 0, 0
    for y in range(h):
        for x in range(w):
            if a[y][x] > 5:
                x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
    out = []
    for y in range(N):
        for x in range(N):
            s = 0
            for sy in range(4):
                for sx in range(4):
                    px = x0 + (x * 4 + sx) * (x1 - x0 + 1) // (N * 4)
                    py = y0 + (y * 4 + sy) * (y1 - y0 + 1) // (N * 4)
                    s += a[py][px]
            out.append(s // 16)
    return out


def generate():
    masks = {}
    provenance = {"commit": COMMIT, "sources": {}}
    for name, path in PNG_PATHS.items():
        blob = git_blob(path)
        provenance["sources"][name] = hashlib.sha256(blob).hexdigest()
        masks[name] = png_mask(blob)
    source = git_blob("crates/ai-usage-app/src/tray_icons.rs")
    for name in ("GEMINI", "KIRO", "MUSE"):
        masks[name] = rasterize(read_path(source.decode("utf-8"), name))
    reference = Path(__file__).resolve().parents[3] / "tests" / "tray_reference"
    manifest = (reference / "manifest.json").read_bytes()
    if hashlib.sha256(manifest).hexdigest() != "446843b6ff95cf8e0c6754e521a681ea69fb52994d34813ee49d1b8d6e966bfc":
        raise ValueError("unrecognized tray capture manifest")
    pinned = json.loads(manifest)
    if pinned["commit"] != COMMIT or pinned["tray_icons.rs"] != hashlib.sha256(source).hexdigest():
        raise ValueError("different Rust renderer")
    for name, alpha in masks.items():
        filename = name.lower() + ".alpha"
        data = (reference / filename).read_bytes()
        if len(data) != N*N or hashlib.sha256(data).hexdigest() != pinned["sha256"][filename]:
            raise ValueError(f"{filename}: invalid frozen capture")
        if bytes(alpha) != data:
            raise ValueError(f"{name}: regenerated alpha differs from the original renderer")
    provenance["masks"] = {k: hashlib.sha256(bytes(v)).hexdigest() for k, v in masks.items()}
    return masks, provenance


def erosion_tables(solid):
    """Mirror of `artwork_build` in pixels.odin: 3x3 minimum interior with a
    zero border, outline = solid - min(solid, interior) and the bottom-up
    cumulative interior mass fraction (sequential IEEE double sums)."""
    interior = [0] * (N * N)
    for y in range(1, N - 1):
        for x in range(1, N - 1):
            interior[y * N + x] = min(
                solid[yy * N + xx] for yy in range(y - 1, y + 2) for xx in range(x - 1, x + 2)
            )
    outline = [solid[i] - min(solid[i], interior[i]) for i in range(N * N)]
    cum = []
    total = 0.0
    for k in range(N):
        y = N - 1 - k
        s = 0.0
        for x in range(N):
            s += float(interior[y * N + x])
        cum.append(s)
        total += s
    run = 0.0
    out = []
    for k in range(N):
        run += cum[k]
        out.append(run / total if total > 0 else 0.0)
    return interior, outline, out


def odin_f64(v):
    text = repr(float(v))
    if "e" in text:
        mant, exp = text.split("e")
        text = mant + "e" + str(int(exp))
    if "." not in text and "e" not in text:
        text += ".0"
    return text


def render(masks, provenance):
    lines = [
        "package tray_model",
        "",
        "// GENERATED by tools/gen_masks.py from git blobs at the frozen commit.",
        "// Do not edit. `python3 -B odin/tray_model/tools/gen_masks.py --check` verifies it.",
        f"// commit {provenance['commit']}",
    ]
    for k in sorted(masks):
        lines.append(f"// mask {k} sha256 {provenance['masks'][k]}")
    lines.append("")
    for k in ("CLAUDE", "CODEX", "GEMINI", "KIRO", "MUSE"):
        lines.append("@(private)")
        lines.append(f"MASK_{k} := [{N * N}]u8 {{")
        v = masks[k]
        for i in range(0, N * N, 36):
            lines.append("\t" + ", ".join(str(x) for x in v[i:i + 36]) + ",")
        lines.append("}")
        lines.append("")
        interior, outline, cum = erosion_tables(v)
        for tag, table in (("INTERIOR", interior), ("OUTLINE", outline)):
            lines.append("@(private)")
            lines.append(f"{tag}_{k} := [{N * N}]u8 {{")
            for i in range(0, N * N, 36):
                lines.append("\t" + ", ".join(str(x) for x in table[i:i + 36]) + ",")
            lines.append("}")
            lines.append("")
        lines.append("@(private)")
        lines.append(f"CUM_{k} := [{N}]f64 {{")
        for i in range(0, N, 4):
            lines.append("\t" + ", ".join(odin_f64(x) for x in cum[i:i + 4]) + ",")
        lines.append("}")
        lines.append("")
    return "\n".join(lines)


def main() -> int:
    masks, prov = generate()
    text = render(masks, prov)
    if "--write" in sys.argv:
        OUT.write_text(text, encoding="utf-8")
        print("wrote", OUT)
    elif "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text(encoding="utf-8") != text:
            print("masks.gen.odin differs from the regenerated masks", file=sys.stderr)
            return 1
        print("masks ok")
    for k in sorted(masks):
        print(k, prov["masks"][k], "mass", sum(masks[k]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
