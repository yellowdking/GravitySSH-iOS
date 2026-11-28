#!/usr/bin/env python3
"""Generates Resources/Assets.xcassets (1024x1024 opaque iOS AppIcon + AccentColor) using Python stdlib only."""
import json
import math
import os
import struct
import zlib


def _write_json(path: str, payload: dict) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(payload, f, indent=2, ensure_ascii=False)
        f.write("\n")


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def make_ios_icon_png(size: int = 1024) -> bytes:
    """Renders an opaque 24-bit RGB Antigravity #0B0D12 icon with cyan/indigo >_ terminal glyph."""
    half = size * 0.5
    inv_size = 1.0 / size
    card_half = size * 0.34
    card_radius = size * 0.095
    border_w = max(2.0, size * 0.012)
    aa = 1.25

    xs = [x + 0.5 for x in range(size)]
    nx_arr = [(x - half) * inv_size for x in xs]
    dx_card = [max(abs(x - half) - card_half + card_radius, 0.0) for x in xs]
    in_dx = [abs(x - half) - card_half + card_radius for x in xs]

    rows = []
    for y in range(size):
        yc = y + 0.5
        ny = (yc - half) * inv_size
        dy_pos = max(abs(yc - half) - card_half + card_radius, 0.0)
        in_dy = abs(yc - half) - card_half + card_radius
        gy_glow = (yc - size * 0.26) * inv_size

        row = bytearray([0])  # PNG filter type 0 (None)
        for i in range(size):
            nx = nx_arr[i]
            # Base #0B0D12 -> #10131A subtle vertical-diagonal dark gradient
            t = (xs[i] + yc) * (0.5 * inv_size)
            r = 11.0 + 5.0 * (1.0 - t)
            g = 13.0 + 6.0 * (1.0 - t)
            b = 18.0 + 10.0 * (1.0 - t)

            # Ambient top-left indigo/cyan glow
            gx = (xs[i] - size * 0.30) * inv_size
            glow = max(0.0, 1.0 - math.hypot(gx, gy_glow) * 1.45)
            if glow > 0.0:
                g2 = glow * glow
                r += g2 * 38.0
                g += g2 * 56.0
                b += g2 * 118.0

            # Inner elevated rounded card + crisp indigo/cyan border
            sd_card = math.hypot(dx_card[i], dy_pos) + min(max(in_dx[i], in_dy), 0.0) - card_radius
            if sd_card < aa:
                card_cov = max(0.0, min(1.0, (aa - sd_card) / (2.0 * aa)))
                cr = 21.0 + 14.0 * max(0.0, 1.0 - (nx + ny + 0.7))
                cg = 25.0 + 18.0 * max(0.0, 1.0 - (nx + ny + 0.7))
                cb = 34.0 + 28.0 * max(0.0, 1.0 - (nx + ny + 0.7))
                r = r * (1.0 - card_cov) + cr * card_cov
                g = g * (1.0 - card_cov) + cg * card_cov
                b = b * (1.0 - card_cov) + cb * card_cov

                border_dist = abs(sd_card + border_w * 0.5) - border_w * 0.5
                if border_dist < aa:
                    bcov = max(0.0, min(1.0, (aa - border_dist) / (2.0 * aa))) * 0.85
                    bt = max(0.0, min(1.0, (nx + 0.35) / 0.70))
                    br = 99.0 * (1.0 - bt) + 56.0 * bt
                    bg_c = 102.0 * (1.0 - bt) + 189.0 * bt
                    bb = 241.0 * (1.0 - bt) + 248.0 * bt
                    r = r * (1.0 - bcov) + br * bcov
                    g = g * (1.0 - bcov) + bg_c * bcov
                    b = b * (1.0 - bcov) + bb * bcov

            # Crisp `>_` glyph via signed distance to segments
            # `>` chevron from (-0.20, -0.14) -> (-0.03, 0.00) -> (-0.20, +0.14)
            glyph_sd = 10.0
            if -0.26 <= nx <= 0.30 and -0.22 <= ny <= 0.24:
                # Upper arm: A(-0.20, -0.135) -> B(-0.025, 0.0)
                ax, ay, bx, by = -0.20, -0.135, -0.025, 0.0
                abx, aby = bx - ax, by - ay
                ab2 = abx * abx + aby * aby
                u1 = max(0.0, min(1.0, ((nx - ax) * abx + (ny - ay) * aby) / ab2))
                d1 = math.hypot(nx - (ax + u1 * abx), ny - (ay + u1 * aby)) - 0.034

                # Lower arm: B(-0.025, 0.0) -> C(-0.20, +0.135)
                cx_p, cy_p = -0.20, 0.135
                bcx, bcy = cx_p - bx, cy_p - by
                bc2 = bcx * bcx + bcy * bcy
                u2 = max(0.0, min(1.0, ((nx - bx) * bcx + (ny - by) * bcy) / bc2))
                d2 = math.hypot(nx - (bx + u2 * bcx), ny - (by + u2 * bcy)) - 0.034

                # `_` underscore bar: (0.045, 0.125) -> (0.215, 0.125)
                ux = max(0.045, min(0.215, nx))
                d3 = math.hypot(nx - ux, ny - 0.125) - 0.031

                glyph_sd = min(d1, d2, d3) * size

            if glyph_sd < aa:
                gcov = max(0.0, min(1.0, (aa - glyph_sd) / (2.0 * aa)))
                gt = max(0.0, min(1.0, (nx + 0.22) / 0.46))
                # Cyan #38BDF8 (56, 189, 248) -> Indigo-Cyan bright highlight
                gr = 56.0 * (1.0 - gt * 0.35) + 99.0 * (gt * 0.35)
                gg = 189.0 * (1.0 - gt * 0.25) + 215.0 * (gt * 0.25)
                gb = 248.0
                r = r * (1.0 - gcov) + gr * gcov
                g = g * (1.0 - gcov) + gg * gcov
                b = b * (1.0 - gcov) + gb * gcov

            row.extend((
                max(0, min(255, int(r + 0.5))),
                max(0, min(255, int(g + 0.5))),
                max(0, min(255, int(b + 0.5))),
            ))
        rows.append(bytes(row))

    raw = b"".join(rows)
    # Color type 2 = 8-bit TrueColor RGB (opaque — required by iOS App Store / actool without alpha warnings)
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"IDAT", zlib.compress(raw, 6))
        + _png_chunk(b"IEND", b"")
    )


def main() -> None:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    xcassets = os.path.join(root, "Resources", "Assets.xcassets")
    appicon_dir = os.path.join(xcassets, "AppIcon.appiconset")
    accent_dir = os.path.join(xcassets, "AccentColor.colorset")

    _write_json(
        os.path.join(xcassets, "Contents.json"),
        {"info": {"author": "xcode", "version": 1}},
    )
    _write_json(
        os.path.join(appicon_dir, "Contents.json"),
        {
            "images": [
                {
                    "filename": "AppIcon-1024.png",
                    "idiom": "universal",
                    "platform": "ios",
                    "size": "1024x1024",
                }
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )
    _write_json(
        os.path.join(accent_dir, "Contents.json"),
        {
            "colors": [
                {
                    "color": {
                        "color-space": "srgb",
                        "components": {
                            "alpha": "1.000",
                            "blue": "0xF8",
                            "green": "0xBD",
                            "red": "0x38",
                        },
                    },
                    "idiom": "universal",
                }
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    icon_path = os.path.join(appicon_dir, "AppIcon-1024.png")
    png_bytes = make_ios_icon_png(1024)
    with open(icon_path, "wb") as f:
        f.write(png_bytes)
    print(f"Generated {icon_path} ({len(png_bytes)} bytes) and Assets.xcassets JSON catalogs.")


if __name__ == "__main__":
    main()
