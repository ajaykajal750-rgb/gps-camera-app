"""Generates assets/logo.png: location pin + camera over a realistic Earth."""
import math
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

N = 1024
S = 2
W = N * S


def make_lattice(seed, n=64):
    return np.random.default_rng(seed).random((n, n, n)).astype(np.float32)


def value_noise(lat, x, y, z):
    n = lat.shape[0]
    x0 = np.floor(x).astype(np.int64)
    y0 = np.floor(y).astype(np.int64)
    z0 = np.floor(z).astype(np.int64)
    fx, fy, fz = x - x0, y - y0, z - z0
    fx = fx * fx * (3 - 2 * fx)
    fy = fy * fy * (3 - 2 * fy)
    fz = fz * fz * (3 - 2 * fz)

    def g(a, b, c):
        return lat[(x0 + a) % n, (y0 + b) % n, (z0 + c) % n]

    c00 = g(0, 0, 0) * (1 - fx) + g(1, 0, 0) * fx
    c10 = g(0, 1, 0) * (1 - fx) + g(1, 1, 0) * fx
    c01 = g(0, 0, 1) * (1 - fx) + g(1, 0, 1) * fx
    c11 = g(0, 1, 1) * (1 - fx) + g(1, 1, 1) * fx
    c0 = c00 * (1 - fy) + c10 * fy
    c1 = c01 * (1 - fy) + c11 * fy
    return c0 * (1 - fz) + c1 * fz


def fbm(seed, p, base_freq, octaves=5, gain=0.5):
    total, amp, norm = 0.0, 1.0, 0.0
    for o in range(octaves):
        lat = make_lattice(seed + o * 17)
        f = base_freq * (2 ** o)
        total = total + amp * value_noise(
            lat, p[0] * f + 11.3, p[1] * f + 5.7, p[2] * f + 3.1)
        norm += amp
        amp *= gain
    return total / norm


def smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def mix(c0, c1, t):
    c0 = np.array(c0, dtype=np.float32)
    c1 = np.array(c1, dtype=np.float32)
    return c0 + (c1 - c0) * t[..., None]


def render_earth(size, seed=7):
    idx = (np.arange(size, dtype=np.float32) + 0.5) / size * 2 - 1
    u, v = np.meshgrid(idx, -idx)
    r2 = u * u + v * v
    inside = r2 <= 1.0
    w = np.sqrt(np.clip(1 - r2, 0, 1))
    alpha = np.clip((1.0 - np.sqrt(r2)) * size * 0.25, 0, 1)

    tilt = math.radians(-25)
    spin = math.radians(-40)
    y1 = v * math.cos(tilt) - w * math.sin(tilt)
    z1 = v * math.sin(tilt) + w * math.cos(tilt)
    x1 = u
    xw = x1 * math.cos(spin) + z1 * math.sin(spin)
    zw = -x1 * math.sin(spin) + z1 * math.cos(spin)
    yw = y1
    p = (xw, yw, zw)

    land_n = fbm(seed, p, 1.1, octaves=6, gain=0.55)
    thr = np.quantile(land_n[inside], 0.66)
    elev = land_n - thr
    is_land = elev > 0

    depth = smooth(0.0, 0.18, -elev)
    ocean = mix((30, 150, 205), (4, 36, 112), depth)

    dry = fbm(seed + 101, p, 2.2, octaves=3)
    lowland = mix((38, 128, 52), (176, 150, 84), smooth(0.45, 0.62, dry))
    hills = smooth(0.03, 0.16, elev)
    land = lowland + (np.array([140, 125, 100], dtype=np.float32) - lowland) * hills[..., None]
    peaks = smooth(0.12, 0.22, elev)
    land = land + (np.array([235, 235, 235], dtype=np.float32) - land) * peaks[..., None]

    col = np.where(is_land[..., None], land, ocean)

    ice = smooth(0.86, 0.95, np.abs(yw) + (fbm(seed + 55, p, 4, 3) - 0.5) * 0.18)
    col = col + (np.array([240, 248, 255], dtype=np.float32) - col) * ice[..., None]
    is_land = is_land | (ice > 0.5)

    cl = fbm(seed + 301, p, 2.6, octaves=5, gain=0.55)
    cloud = smooth(0.54, 0.70, cl) * 0.85
    col = col + (np.array([255, 255, 255], dtype=np.float32) - col) * cloud[..., None]

    L = np.array([-0.55, 0.50, 0.67], dtype=np.float32)
    L = L / np.linalg.norm(L)
    ndl = u * L[0] + v * L[1] + w * L[2]
    lit = smooth(-0.15, 0.75, ndl)
    shade = 0.16 + 0.96 * lit
    out = col * shade[..., None]
    out = out + np.array([0, 8, 30], dtype=np.float32) * (1 - lit)[..., None]

    ocean_mask = (~is_land) & (cloud < 0.3)
    glint = (np.clip(ndl, 0, 1) ** 28) * 0.55
    out = out + (glint * ocean_mask)[..., None] * np.array([255, 250, 235], dtype=np.float32)

    cities = fbm(seed + 701, p, 14, octaves=2)
    lights = smooth(0.66, 0.74, cities) * is_land * smooth(0.55, 0.05, lit) * (ice < 0.3)
    out = out + lights[..., None] * np.array([255, 205, 110], dtype=np.float32) * 0.95

    rim = (1 - w) ** 3.2
    out = out + rim[..., None] * np.array([70, 150, 255], dtype=np.float32) * (0.35 + 0.65 * lit)[..., None]

    out = np.clip(out, 0, 255)
    rgba = np.dstack([out, alpha * 255]).astype(np.uint8)
    rgba[~inside] = 0
    return Image.fromarray(rgba, "RGBA")


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(len(a)))


def vertical_gradient(size, top, bottom):
    img = Image.new("RGBA", (size, size))
    d = ImageDraw.Draw(img)
    for y in range(size):
        d.line([(0, y), (size, y)], fill=lerp(top, bottom, y / (size - 1)) + (255,))
    return img


def make(out_path):
    bg = vertical_gradient(W, (3, 8, 34), (8, 42, 96))

    rng = np.random.default_rng(3)
    sd = ImageDraw.Draw(bg)
    for _ in range(260):
        x, y = rng.random() * W, rng.random() * W
        rad = rng.choice([1.2, 1.6, 2.2, 3.0]) * S / 2
        a = int(rng.integers(90, 230))
        sd.ellipse([x - rad, y - rad, x + rad, y + rad], fill=(255, 255, 255, a))

    gx, gy, R = W * 0.5, W * 0.60, W * 0.385

    glow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse([gx - R * 1.07, gy - R * 1.07, gx + R * 1.07, gy + R * 1.07],
                                 fill=(70, 170, 255, 190))
    glow = glow.filter(ImageFilter.GaussianBlur(W * 0.03))
    bg = Image.alpha_composite(bg, glow)

    size = int(2 * R)
    earth = render_earth(size)
    layer = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    layer.paste(earth, (int(gx - R), int(gy - R)), earth)
    bg = Image.alpha_composite(bg, layer)

    cx, cy = W * 0.5, W * 0.315
    r = W * 0.185
    tip_y = W * 0.625

    shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).ellipse([W * 0.43, tip_y - W * 0.012, W * 0.57, tip_y + W * 0.028],
                                   fill=(0, 10, 30, 170))
    shadow = shadow.filter(ImageFilter.GaussianBlur(W * 0.008))
    bg = Image.alpha_composite(bg, shadow)

    def pin_mask(rr, ty):
        m = Image.new("L", (W, W), 0)
        md = ImageDraw.Draw(m)
        c_t = rr / (ty - cy)
        s_t = math.sqrt(1 - c_t ** 2)
        md.polygon([(cx, ty), (cx - rr * s_t, cy + rr * c_t),
                    (cx + rr * s_t, cy + rr * c_t)], fill=255)
        md.ellipse([cx - rr, cy - rr, cx + rr, cy + rr], fill=255)
        return m

    ow = W * 0.012
    outline = Image.new("RGBA", (W, W), (255, 255, 255, 255))
    outline.putalpha(pin_mask(r + ow, tip_y + ow * 1.6))
    bg = Image.alpha_composite(bg, outline)

    pin_fill = Image.new("RGBA", (W, W))
    pd = ImageDraw.Draw(pin_fill)
    top_y, bot_y = int(cy - r), int(tip_y)
    for y in range(top_y, bot_y + 1):
        t = (y - top_y) / max(1, bot_y - top_y)
        pd.line([(0, y), (W, y)],
                fill=lerp((255, 150, 40), (255, 70, 40), t) + (255,))
    pin_fill.putalpha(pin_mask(r, tip_y))
    bg = Image.alpha_composite(bg, pin_fill)

    top = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(top)
    ri = r * 0.74
    d.ellipse([cx - ri, cy - ri, cx + ri, cy + ri], fill=(255, 255, 255, 255))
    navy = (8, 40, 96, 255)
    bw, bh = ri * 1.32, ri * 0.92
    bx0, by0 = cx - bw / 2, cy - bh / 2 + ri * 0.10
    bx1, by1 = cx + bw / 2, cy + bh / 2 + ri * 0.10
    d.rounded_rectangle(
        [cx - bw * 0.22, by0 - bh * 0.20, cx + bw * 0.22, by0 + bh * 0.10],
        radius=W * 0.010, fill=navy)
    d.rounded_rectangle([bx0, by0, bx1, by1], radius=W * 0.024, fill=navy)
    lcx, lcy = cx, (by0 + by1) / 2
    lr = bh * 0.34
    d.ellipse([lcx - lr, lcy - lr, lcx + lr, lcy + lr], fill=(255, 255, 255, 255))
    lr2 = lr * 0.70
    d.ellipse([lcx - lr2, lcy - lr2, lcx + lr2, lcy + lr2], fill=(255, 98, 40, 255))
    lr3 = lr2 * 0.45
    d.ellipse([lcx - lr3, lcy - lr3, lcx + lr3, lcy + lr3], fill=navy)
    fr = bh * 0.05
    fx, fy = bx1 - bw * 0.12, by0 + bh * 0.16
    d.ellipse([fx - fr, fy - fr, fx + fr, fy + fr], fill=(255, 255, 255, 255))
    bg = Image.alpha_composite(bg, top)

    out = bg.convert("RGB").resize((N, N), Image.LANCZOS)
    folder = os.path.dirname(out_path)
    if folder:
        os.makedirs(folder, exist_ok=True)
    out.save(out_path)


if __name__ == "__main__":
    make(sys.argv[1] if len(sys.argv) > 1 else "assets/logo.png")
    print("saved logo")
