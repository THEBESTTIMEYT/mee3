#!/usr/bin/env python3
"""
Generates standalone PNG app icons (no Assets.car) for iOS 9.3.5:
  - AppIcon60x60@2x.png   (120x120)
  - AppIcon76x76@2x.png   (152x152)
  - AppIcon83.5x83.5@2x.png (167x167)

Uses only the Python standard library (zlib + struct) so no Pillow install is required.
"""
import os
import struct
import sys
import zlib


def write_png(path: str, width: int, height: int, rgba_bytes: bytes) -> None:
    def chunk(chunk_type: bytes, data: bytes) -> bytes:
        c = chunk_type + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    raw_rows = bytearray()
    stride = width * 4
    for y in range(height):
        raw_rows.append(0)  # filter type 0 (None)
        raw_rows.extend(rgba_bytes[y * stride : (y + 1) * stride])

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    png_data = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw_rows), 9))
        + chunk(b"IEND", b"")
    )
    with open(path, "wb") as f:
        f.write(png_data)


def render_messenger_icon(size: int) -> bytes:
    buf = bytearray(size * size * 4)
    cx = size * 0.5
    cy = size * 0.48
    rx = size * 0.30
    ry = size * 0.27

    for y in range(size):
        # Smooth Messenger blue gradient (#0099FF -> #006FFF)
        t = y / max(1, size - 1)
        bg_r = 0
        bg_g = int(153 - 42 * t)
        bg_b = 255

        for x in range(size):
            r, g, b = bg_r, bg_g, bg_b

            # White speech bubble ellipse
            dx = (x - cx) / rx
            dy = (y - cy) / ry
            in_bubble = (dx * dx + dy * dy) <= 1.0

            # Speech bubble tail (bottom-left triangle)
            tx = (x - (cx - size * 0.16)) / (size * 0.12)
            ty = (y - (cy + size * 0.20)) / (size * 0.14)
            in_tail = (ty >= 0.0) and (ty <= 1.0) and (tx >= -0.35 * (1.0 - ty)) and (tx <= 0.85 * (1.0 - ty))

            if in_bubble or in_tail:
                r, g, b = 255, 255, 255

                # Crisp blue lightning bolt zigzag across center
                nx = (x - cx) / size
                ny = (y - cy) / size
                if abs(ny) < 0.09:
                    # Centered diagonal bolt bar
                    target_y = -0.38 * nx
                    if abs(ny - target_y) < 0.038 and abs(nx) < 0.17:
                        r, g, b = 0, 132, 255

            idx = (y * size + x) * 4
            buf[idx] = r
            buf[idx + 1] = g
            buf[idx + 2] = b
            buf[idx + 3] = 255

    return bytes(buf)


def main() -> None:
    out_dir = sys.argv[1] if len(sys.argv) > 1 else "build/Messenger.app"
    os.makedirs(out_dir, exist_ok=True)
    targets = [
        ("AppIcon60x60@2x.png", 120),
        ("AppIcon76x76@2x.png", 152),
        ("AppIcon83.5x83.5@2x.png", 167),
    ]
    for filename, dim in targets:
        dest = os.path.join(out_dir, filename)
        write_png(dest, dim, dim, render_messenger_icon(dim))
        print(f"Generated {dest} ({dim}x{dim})")


if __name__ == "__main__":
    main()
