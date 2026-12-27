#!/usr/bin/env python3
"""Generate crisp Android launcher, round, adaptive, and notification icons
from the app's original 1024x1024 icon embedded in app/src-tauri/icons/icon.icns.

Zero external Python dependencies (uses stdlib struct + zlib only).
"""

from __future__ import annotations

import math
import struct
import sys
import zlib
from pathlib import Path

ICNS_SIGNATURE = b"icns"
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"

LEGACY_SIZES = {
    "mdpi": 48,
    "hdpi": 72,
    "xhdpi": 96,
    "xxhdpi": 144,
    "xxxhdpi": 192,
}

ADAPTIVE_SIZES = {
    "mdpi": 108,
    "hdpi": 162,
    "xhdpi": 216,
    "xxhdpi": 324,
    "xxxhdpi": 432,
}

NOTIF_SIZES = {
    "mdpi": 24,
    "hdpi": 36,
    "xhdpi": 48,
    "xxhdpi": 72,
    "xxxhdpi": 96,
}


def extract_ic10_png(icns_path: Path) -> bytes:
    data = icns_path.read_bytes()
    if len(data) < 8 or data[:4] != ICNS_SIGNATURE:
        raise ValueError(f"Invalid ICNS file: {icns_path}")
    off = 8
    candidates: list[tuple[int, bytes]] = []
    while off + 8 <= len(data):
        tag, size = struct.unpack(">4sI", data[off : off + 8])
        if size < 8 or off + size > len(data):
            break
        payload = data[off + 8 : off + size]
        if payload.startswith(PNG_SIGNATURE):
            if tag == b"ic10":
                return payload
            candidates.append((len(payload), payload))
        off += size
    if not candidates:
        raise ValueError(f"No PNG icon found inside {icns_path}")
    candidates.sort(key=lambda item: item[0], reverse=True)
    return candidates[0][1]


def _paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def decode_rgba_png(png_bytes: bytes) -> tuple[int, int, bytearray]:
    if not png_bytes.startswith(PNG_SIGNATURE):
        raise ValueError("Not a PNG stream")
    off = 8
    width = height = bit_depth = color_type = interlace = 0
    idat = bytearray()
    while off + 8 <= len(png_bytes):
        length, ctype = struct.unpack(">I4s", png_bytes[off : off + 8])
        chunk = png_bytes[off + 8 : off + 8 + length]
        off += 12 + length
        if ctype == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = struct.unpack(">IIBBBBB", chunk)
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break
    if bit_depth != 8 or color_type != 6 or interlace != 0:
        raise ValueError(f"Unsupported PNG format: bit_depth={bit_depth} color_type={color_type} interlace={interlace}")

    raw = zlib.decompress(bytes(idat))
    bpp = 4
    stride = width * bpp
    out = bytearray(height * stride)
    pos = 0
    for y in range(height):
        flt = raw[pos]
        pos += 1
        row_start = y * stride
        prev_start = (y - 1) * stride
        for x in range(stride):
            val = raw[pos]
            pos += 1
            left = out[row_start + x - bpp] if x >= bpp else 0
            up = out[prev_start + x] if y > 0 else 0
            ul = out[prev_start + x - bpp] if (y > 0 and x >= bpp) else 0
            if flt == 0:
                rec = val
            elif flt == 1:
                rec = (val + left) & 0xFF
            elif flt == 2:
                rec = (val + up) & 0xFF
            elif flt == 3:
                rec = (val + ((left + up) >> 1)) & 0xFF
            elif flt == 4:
                rec = (val + _paeth(left, up, ul)) & 0xFF
            else:
                raise ValueError(f"Unknown PNG filter: {flt}")
            out[row_start + x] = rec
    return width, height, out


def encode_rgba_png(width: int, height: int, pixels: bytes | bytearray) -> bytes:
    def chunk(ctype: bytes, payload: bytes) -> bytes:
        crc = zlib.crc32(ctype + payload) & 0xFFFFFFFF
        return struct.pack(">I", len(payload)) + ctype + payload + struct.pack(">I", crc)

    stride = width * 4
    raw = bytearray(height * (stride + 1))
    for y in range(height):
        dst = y * (stride + 1)
        raw[dst] = 0  # filter None
        src = y * stride
        raw[dst + 1 : dst + 1 + stride] = pixels[src : src + stride]

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return PNG_SIGNATURE + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")


def resize_area_rgba(src: bytearray, sw: int, sh: int, dw: int, dh: int) -> bytearray:
    """High-quality premultiplied-alpha box/area downsampler (crisp, zero dark fringes)."""
    dst = bytearray(dw * dh * 4)
    scale_x = sw / dw
    scale_y = sh / dh
    for y in range(dh):
        sy0 = y * scale_y
        sy1 = (y + 1) * scale_y
        iy0 = int(math.floor(sy0))
        iy1 = min(sh - 1, int(math.ceil(sy1)) - 1)
        for x in range(dw):
            sx0 = x * scale_x
            sx1 = (x + 1) * scale_x
            ix0 = int(math.floor(sx0))
            ix1 = min(sw - 1, int(math.ceil(sx1)) - 1)

            acc_r = acc_g = acc_b = acc_a = acc_w = 0.0
            for sy in range(iy0, iy1 + 1):
                wy = min(sy1, sy + 1.0) - max(sy0, float(sy))
                if wy <= 0.0:
                    continue
                row = sy * sw * 4
                for sx in range(ix0, ix1 + 1):
                    wx = min(sx1, sx + 1.0) - max(sx0, float(sx))
                    if wx <= 0.0:
                        continue
                    w = wx * wy
                    idx = row + sx * 4
                    a = src[idx + 3] / 255.0
                    acc_r += src[idx] * a * w
                    acc_g += src[idx + 1] * a * w
                    acc_b += src[idx + 2] * a * w
                    acc_a += a * w
                    acc_w += w

            didx = (y * dw + x) * 4
            if acc_a > 1e-6 and acc_w > 0.0:
                dst[didx] = max(0, min(255, int(round(acc_r / acc_a))))
                dst[didx + 1] = max(0, min(255, int(round(acc_g / acc_a))))
                dst[didx + 2] = max(0, min(255, int(round(acc_b / acc_a))))
                dst[didx + 3] = max(0, min(255, int(round((acc_a / acc_w) * 255.0))))
            else:
                dst[didx] = dst[didx + 1] = dst[didx + 2] = dst[didx + 3] = 0
    return dst


def sample_bg_color(pixels: bytearray, w: int, h: int) -> tuple[int, int, int]:
    """Sample background navy color cleanly from inside the squircle corner."""
    px = int(w * 0.23)
    py = int(h * 0.23)
    idx = (py * w + px) * 4
    return pixels[idx], pixels[idx + 1], pixels[idx + 2]


def make_emblem_transparent(pixels: bytearray, w: int, h: int, bg: tuple[int, int, int]) -> bytearray:
    """Turn the solid navy background transparent while preserving every bright ring/gear pixel cleanly."""
    br, bg_g, bb = bg
    out = bytearray(len(pixels))
    for i in range(0, len(pixels), 4):
        r, g, b, a = pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]
        if a < 16:
            continue
        dist = math.sqrt((r - br) ** 2 + (g - bg_g) ** 2 + (b - bb) ** 2)
        if dist <= 18.0:
            # Pure background
            continue
        if dist >= 44.0:
            out[i] = r
            out[i + 1] = g
            out[i + 2] = b
            out[i + 3] = a
        else:
            t = (dist - 18.0) / (44.0 - 18.0)
            out[i] = r
            out[i + 1] = g
            out[i + 2] = b
            out[i + 3] = max(0, min(255, int(round(a * t))))
    return out


def crop_tight_square(pixels: bytearray, w: int, h: int, alpha_threshold: int = 24) -> tuple[int, bytearray]:
    min_x, min_y = w, h
    max_x = max_y = -1
    for y in range(h):
        row = y * w * 4
        for x in range(w):
            if pixels[row + x * 4 + 3] >= alpha_threshold:
                if x < min_x:
                    min_x = x
                if x > max_x:
                    max_x = x
                if y < min_y:
                    min_y = y
                if y > max_y:
                    max_y = y
    if max_x < min_x or max_y < min_y:
        return w, pixels
    bw = max_x - min_x + 1
    bh = max_y - min_y + 1
    side = max(bw, bh)
    cx = (min_x + max_x) / 2.0
    cy = (min_y + max_y) / 2.0
    x0 = int(round(cx - side / 2.0))
    y0 = int(round(cy - side / 2.0))
    out = bytearray(side * side * 4)
    for y in range(side):
        sy = y0 + y
        if sy < 0 or sy >= h:
            continue
        for x in range(side):
            sx = x0 + x
            if sx < 0 or sx >= w:
                continue
            sidx = (sy * w + sx) * 4
            didx = (y * side + x) * 4
            out[didx : didx + 4] = pixels[sidx : sidx + 4]
    return side, out


def place_centered(canvas_size: int, emblem: bytearray, emblem_size: int, bg: tuple[int, int, int] | None) -> bytearray:
    canvas = bytearray(canvas_size * canvas_size * 4)
    if bg is not None:
        r, g, b = bg
        for i in range(0, len(canvas), 4):
            canvas[i] = r
            canvas[i + 1] = g
            canvas[i + 2] = b
            canvas[i + 3] = 255
    ox = (canvas_size - emblem_size) // 2
    oy = (canvas_size - emblem_size) // 2
    for y in range(emblem_size):
        dy = oy + y
        if dy < 0 or dy >= canvas_size:
            continue
        for x in range(emblem_size):
            dx = ox + x
            if dx < 0 or dx >= canvas_size:
                continue
            sidx = (y * emblem_size + x) * 4
            didx = (dy * canvas_size + dx) * 4
            sa = emblem[sidx + 3] / 255.0
            if sa <= 0.0:
                continue
            if bg is None:
                canvas[didx : didx + 4] = emblem[sidx : sidx + 4]
            else:
                inv = 1.0 - sa
                canvas[didx] = int(round(emblem[sidx] * sa + canvas[didx] * inv))
                canvas[didx + 1] = int(round(emblem[sidx + 1] * sa + canvas[didx + 1] * inv))
                canvas[didx + 2] = int(round(emblem[sidx + 2] * sa + canvas[didx + 2] * inv))
                canvas[didx + 3] = 255
    return canvas


def apply_rounded_rect_mask(pixels: bytearray, size: int, radius_frac: float = 0.22) -> bytearray:
    out = bytearray(pixels)
    r = size * radius_frac
    for y in range(size):
        for x in range(size):
            dx = max(abs(x + 0.5 - size / 2.0) - (size / 2.0 - r), 0.0)
            dy = max(abs(y + 0.5 - size / 2.0) - (size / 2.0 - r), 0.0)
            dist = math.sqrt(dx * dx + dy * dy) - r
            if dist >= 0.75:
                out[(y * size + x) * 4 + 3] = 0
            elif dist > -0.75:
                cov = (0.75 - dist) / 1.5
                idx = (y * size + x) * 4 + 3
                out[idx] = max(0, min(255, int(round(out[idx] * cov))))
    return out


def apply_circle_mask(pixels: bytearray, size: int) -> bytearray:
    out = bytearray(pixels)
    center = size / 2.0
    radius = size / 2.0 - 0.5
    for y in range(size):
        for x in range(size):
            dist = math.sqrt((x + 0.5 - center) ** 2 + (y + 0.5 - center) ** 2) - radius
            if dist >= 0.75:
                out[(y * size + x) * 4 + 3] = 0
            elif dist > -0.75:
                cov = (0.75 - dist) / 1.5
                idx = (y * size + x) * 4 + 3
                out[idx] = max(0, min(255, int(round(out[idx] * cov))))
    return out


def to_white_silhouette(pixels: bytearray) -> bytearray:
    out = bytearray(len(pixels))
    for i in range(0, len(pixels), 4):
        a = pixels[i + 3]
        if a > 0:
            # Slightly boost mid-alphas so small 24dp notification icons stay crisp and legible.
            boosted = min(255, int(round((a / 255.0) ** 0.75 * 255.0)))
            out[i] = 255
            out[i + 1] = 255
            out[i + 2] = 255
            out[i + 3] = boosted
    return out


def generate_android_icons(icns_path: Path, res_dir: Path) -> None:
    png_bytes = extract_ic10_png(icns_path)
    sw, sh, src_pixels = decode_rgba_png(png_bytes)
    bg = sample_bg_color(src_pixels, sw, sh)
    bg_hex = f"#{bg[0]:02x}{bg[1]:02x}{bg[2]:02x}"
    print(f"Original icon: {sw}x{sh}, sampled bg={bg_hex}")

    emblem_full = make_emblem_transparent(src_pixels, sw, sh, bg)
    emblem_side, emblem_crop = crop_tight_square(emblem_full, sw, sh)
    print(f"Cropped emblem: {emblem_side}x{emblem_side}")

    # Remove conflicting Tauri default launcher vector resources.
    for stale in [
        res_dir / "drawable" / "ic_launcher_background.xml",
        res_dir / "drawable" / "ic_launcher_foreground.xml",
        res_dir / "drawable-v24" / "ic_launcher_foreground.xml",
    ]:
        if stale.exists():
            stale.unlink()

    # Background color resource matching the original icon navy fill.
    values_dir = res_dir / "values"
    values_dir.mkdir(parents=True, exist_ok=True)
    (values_dir / "ic_launcher_background.xml").write_text(
        f'<?xml version="1.0" encoding="utf-8"?>\n'
        f'<resources>\n'
        f'    <color name="ic_launcher_background">{bg_hex}</color>\n'
        f'</resources>\n',
        encoding="utf-8",
    )

    # Adaptive icon XML (API 26+).
    anydpi = res_dir / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    adaptive_xml = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        '</adaptive-icon>\n'
    )
    (anydpi / "ic_launcher.xml").write_text(adaptive_xml, encoding="utf-8")
    (anydpi / "ic_launcher_round.xml").write_text(adaptive_xml, encoding="utf-8")

    # Legacy + round launcher icons.
    for density, size in LEGACY_SIZES.items():
        out_dir = res_dir / f"mipmap-{density}"
        out_dir.mkdir(parents=True, exist_ok=True)
        emblem_sz = max(1, int(round(size * 0.78)))
        emblem_resized = resize_area_rgba(emblem_crop, emblem_side, emblem_side, emblem_sz, emblem_sz)
        square = place_centered(size, emblem_resized, emblem_sz, bg)
        rounded = apply_rounded_rect_mask(square, size, 0.22)
        (out_dir / "ic_launcher.png").write_bytes(encode_rgba_png(size, size, rounded))

        emblem_r_sz = max(1, int(round(size * 0.76)))
        emblem_r_resized = resize_area_rgba(emblem_crop, emblem_side, emblem_side, emblem_r_sz, emblem_r_sz)
        circle = apply_circle_mask(place_centered(size, emblem_r_resized, emblem_r_sz, bg), size)
        (out_dir / "ic_launcher_round.png").write_bytes(encode_rgba_png(size, size, circle))

    # Adaptive foreground (emblem fitted inside the 66dp inner safe zone of 108dp canvas).
    for density, size in ADAPTIVE_SIZES.items():
        out_dir = res_dir / f"mipmap-{density}"
        out_dir.mkdir(parents=True, exist_ok=True)
        emblem_sz = max(1, int(round(size * 0.58)))
        emblem_resized = resize_area_rgba(emblem_crop, emblem_side, emblem_side, emblem_sz, emblem_sz)
        fg = place_centered(size, emblem_resized, emblem_sz, None)
        (out_dir / "ic_launcher_foreground.png").write_bytes(encode_rgba_png(size, size, fg))

    # Monochrome white notification status bar icon (ic_stat_forge).
    for density, size in NOTIF_SIZES.items():
        out_dir = res_dir / f"drawable-{density}"
        out_dir.mkdir(parents=True, exist_ok=True)
        emblem_sz = max(1, int(round(size * 0.88)))
        emblem_resized = resize_area_rgba(emblem_crop, emblem_side, emblem_side, emblem_sz, emblem_sz)
        mono = to_white_silhouette(place_centered(size, emblem_resized, emblem_sz, None))
        (out_dir / "ic_stat_forge.png").write_bytes(encode_rgba_png(size, size, mono))

    print(f"Generated Android icons into {res_dir}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(f"Usage: {sys.argv[0]} <path/to/icon.icns> <path/to/android/res>")
    generate_android_icons(Path(sys.argv[1]), Path(sys.argv[2]))
