#!/usr/bin/env python3
"""
Generates a 1024x1024 WinPad AppIcon PNG using pure Python stdlib (no Pillow).
"""
import pathlib
import struct
import sys
import zlib

SIZE = 1024
OUT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "WinPad/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")


def clamp(v: float) -> int:
    return max(0, min(255, int(v)))


def rounded_rect_alpha(x: float, y: float, x0: float, y0: float, x1: float, y1: float, r: float) -> float:
    cx = max(x0 + r, min(x, x1 - r))
    cy = max(y0 + r, min(y, y1 - r))
    dx = x - cx
    dy = y - cy
    dist = (dx * dx + dy * dy) ** 0.5 - r
    return max(0.0, min(1.0, 0.5 - dist))


def main() -> None:
    OUT.parent.mkdir(parents=True, exist_ok=True)
    rows = bytearray()
    for y in range(SIZE):
        rows.append(0)  # PNG filter type 0
        ny = y / (SIZE - 1)
        for x in range(SIZE):
            nx = x / (SIZE - 1)
            # Deep obsidian-to-navy backdrop
            r = 8 + 14 * (1 - ny) + 10 * nx
            g = 14 + 26 * (1 - ny) + 28 * nx
            b = 30 + 52 * (1 - ny) + 46 * nx

            # Subtle cyan glow top-right
            dx_g = nx - 0.72
            dy_g = ny - 0.25
            glow = max(0.0, 1.0 - ((dx_g * dx_g + dy_g * dy_g) ** 0.5) / 0.65)
            glow2 = glow * glow
            r += 18 * glow2
            g += 75 * glow2
            b += 110 * glow2

            # Glass bezel frame
            frame_outer = rounded_rect_alpha(x, y, 130, 175, 894, 849, 108)
            frame_inner = rounded_rect_alpha(x, y, 146, 191, 878, 833, 94)
            bezel = max(0.0, frame_outer - frame_inner)
            if frame_inner > 0:
                r = r * (1 - 0.35 * frame_inner) + 18 * (0.35 * frame_inner)
                g = g * (1 - 0.35 * frame_inner) + 34 * (0.35 * frame_inner)
                b = b * (1 - 0.35 * frame_inner) + 64 * (0.35 * frame_inner)
            if bezel > 0:
                r = r * (1 - bezel) + 56 * bezel
                g = g * (1 - bezel) + 189 * bezel
                b = b * (1 - bezel) + 248 * bezel

            # 4 Windows-style luminous glass panes centered inside bezel
            panes = [
                (266, 280, 494, 496, (238, 246, 255)),
                (530, 280, 758, 496, (212, 234, 255)),
                (266, 528, 494, 744, (212, 234, 255)),
                (530, 528, 758, 744, (56, 189, 248)),
            ]
            for x0, y0, x1, y1, (pr, pg, pb) in panes:
                a = rounded_rect_alpha(x, y, x0, y0, x1, y1, 28)
                if a > 0:
                    r = r * (1 - a) + pr * a
                    g = g * (1 - a) + pg * a
                    b = b * (1 - a) + pb * a

            rows.extend((clamp(r), clamp(g), clamp(b), 255))

    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(rows), level=6)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")
    OUT.write_bytes(png)
    print(f"Generated {OUT} ({len(png)} bytes)")


if __name__ == "__main__":
    main()
