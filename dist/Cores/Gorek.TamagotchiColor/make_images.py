#!/usr/bin/env python3
"""Build the Pocket menu images (original artwork; the smile in tools/art/smile.png is Gorek's).

  Platforms/_images/tamagotchi.bin   platform banner, 521x165
  Cores/Gorek.TamagotchiColor/icon.bin  core icon, 36x36

Pocket image format: 16-bit monochrome, brightness in the upper 8 bits
(0xFF00 = white), written high byte first, image rotated 90 degrees
counter-clockwise. Matches the files shipped by existing cores.

Usage: python3 tools/make_images.py [--preview DIR]
"""
import os
import sys
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DIST = os.path.join(ROOT, "dist")
FONT_BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
FONT_REG = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
SS = 4  # supersampling factor for smooth edges


def font(path, size):
    try:
        return ImageFont.truetype(path, size)
    except OSError:
        return ImageFont.load_default()


def to_pocket_bin(img, path):
    """Grayscale PIL image -> Pocket .bin (rotated 90 CCW, 16-bit, high byte = brightness)."""
    rot = img.convert("L").rotate(90, expand=True)
    out = bytearray()
    for v in rot.tobytes():
        out += bytes((v, 0))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(out)


def egg_mask(size, cx, cy, a, b, k=0.12, steps=400):
    """Egg outline (wider at the bottom): half-width a, half-height b."""
    import math
    m = Image.new("L", size, 0)
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        st = math.sin(t)
        pts.append((cx + a * math.cos(t) * (1 + k * st), cy + b * st))
    ImageDraw.Draw(m).polygon(pts, fill=255)
    return m


def vgrad(size, top, bottom, y0=0, y1=None):
    """Vertical gradient image between grey levels top and bottom."""
    w, h = size
    y1 = h if y1 is None else y1
    g = Image.new("L", size)
    px = g.load()
    for y in range(h):
        k = min(1.0, max(0.0, (y - y0) / max(1, (y1 - y0))))
        v = int(top + (bottom - top) * k)
        for x in range(w):
            px[x, y] = v
    return g


def keep_largest(img, n):
    """Mask (0/255) of the n largest bright connected regions of img, grown by 1 px."""
    w, h = img.size
    px = img.load()
    seen = bytearray(w * h)
    comps = []
    for y in range(h):
        for x in range(w):
            if px[x, y] and not seen[y * w + x]:
                stack, pts = [(x, y)], []
                seen[y * w + x] = 1
                while stack:
                    cx, cy = stack.pop()
                    pts.append((cx, cy))
                    for dx in (-1, 0, 1):
                        for dy in (-1, 0, 1):
                            nx, ny = cx + dx, cy + dy
                            if 0 <= nx < w and 0 <= ny < h and px[nx, ny] and not seen[ny * w + nx]:
                                seen[ny * w + nx] = 1
                                stack.append((nx, ny))
                comps.append(pts)
    comps.sort(key=len, reverse=True)
    m = Image.new("L", (w, h), 0)
    mp = m.load()
    for pts in comps[:n]:
        for x, y in pts:
            mp[x, y] = 255
    return m.filter(ImageFilter.MaxFilter(3))


SMILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "art", "smile.png")


def platform_image():
    W, H = 521, 165
    BW, BH = W * SS, H * SS
    big = Image.new("L", (BW, BH), 0)

    # --- egg-shaped handheld (black and white), left side
    cx, cy = 92 * SS, 84 * SS
    a, b = 60 * SS, 76 * SS
    top, bot = cy - b, cy + b
    # faint outline so the black rim reads against the black background
    big.paste(120, (0, 0), egg_mask((BW, BH), cx, cy, a + SS, b + SS))
    # outer glossy black rim with a highlight band near its top
    big.paste(vgrad((BW, BH), 90, 10, top, bot), (0, 0), egg_mask((BW, BH), cx, cy, a, b))
    # thin bright edge just inside the rim
    big.paste(225, (0, 0), egg_mask((BW, BH), cx, cy + SS, a - 8 * SS, b - 8 * SS))
    # silver shell: light at the top, darker towards the bottom
    shell = egg_mask((BW, BH), cx, cy + SS, a - 10 * SS, b - 10 * SS)
    big.paste(vgrad((BW, BH), 210, 90, top, bot), (0, 0), shell)
    # soft specular highlight on the upper left of the shell (kept inside it)
    hl = egg_mask((BW, BH), cx - 16 * SS, cy - 40 * SS, 24 * SS, 16 * SS, k=0).filter(ImageFilter.GaussianBlur(6 * SS))
    hl = ImageChops.multiply(hl.point(lambda v: v * 0.55), shell)
    big.paste(250, (0, 0), hl)
    d = ImageDraw.Draw(big)

    # screen: bright bezel, dark outline, black screen with the smile
    sw = 54 * SS
    sx, sy = cx - sw // 2, cy - 38 * SS
    d.rounded_rectangle([sx - 9 * SS, sy - 9 * SS, sx + sw + 9 * SS, sy + sw + 9 * SS], radius=12 * SS, fill=25)
    d.rounded_rectangle([sx - 7 * SS, sy - 7 * SS, sx + sw + 7 * SS, sy + sw + 7 * SS], radius=10 * SS, fill=235)
    d.rounded_rectangle([sx - 2 * SS, sy - 2 * SS, sx + sw + 2 * SS, sy + sw + 2 * SS], radius=5 * SS, fill=60)
    d.rounded_rectangle([sx, sy, sx + sw, sy + sw], radius=4 * SS, fill=0)
    try:
        sm = Image.open(SMILE).convert("RGBA")
        bg = Image.new("RGBA", sm.size, (0, 0, 0, 255))
        sm = Image.alpha_composite(bg, sm).convert("L").crop((0, 1, 73, 62))   # drop the light frame rows
        sm = sm.point(lambda v: 0 if v < 70 else min(255, int((v - 70) * 1.6)))   # dark field -> black, grin -> white
        sm = ImageChops.multiply(sm, keep_largest(sm, 3))   # eyes + grin only, no stray marks
        fit = int(sw * 0.86)
        scale = fit / max(sm.size)
        sm = sm.resize((int(sm.size[0] * scale), int(sm.size[1] * scale)), Image.LANCZOS)
        big.paste(sm, (cx - sm.size[0] // 2, sy + (sw - sm.size[1]) // 2))
    except OSError:
        pass

    # three round buttons along the bottom
    for bx in (-21, 0, 21):
        r = 7 * SS
        bxp, byp = cx + bx * SS, cy + 46 * SS
        d.ellipse([bxp - r - SS, byp - r - SS, bxp + r + SS, byp + r + SS], fill=30)
        d.ellipse([bxp - r, byp - r, bxp + r, byp + r], fill=200)
        d.ellipse([bxp - r + 2 * SS, byp - r + 2 * SS, bxp + r - 4 * SS, byp + r - 5 * SS], fill=240)

    img = big.resize((W, H), Image.LANCZOS)
    d = ImageDraw.Draw(img)

    # --- text, right side
    d.text((186, 34), "Tamagotchi", font=font(FONT_BOLD, 50), fill=255)
    d.text((189, 92), "COLOR", font=font(FONT_BOLD, 30), fill=200)
    d.text((190, 132), "S1C33  \u00b7  port of tamaemu", font=font(FONT_REG, 15), fill=120)
    return img


def smile_mask():
    """User's smile (eyes + grin) as a white-on-black L image, stray marks removed."""
    sm = Image.open(SMILE).convert("RGBA")
    bg = Image.new("RGBA", sm.size, (0, 0, 0, 255))
    sm = Image.alpha_composite(bg, sm).convert("L").crop((0, 1, 73, 62))
    sm = sm.point(lambda v: 0 if v < 70 else min(255, int((v - 70) * 1.6)))
    return ImageChops.multiply(sm, keep_largest(sm, 3))


def icon_image():
    """Core icon (also used as the author avatar by the openFPGA Library): Gorek's smile."""
    N = 36
    big = Image.new("L", (N * SS, N * SS), 0)
    d = ImageDraw.Draw(big)
    # white rounded frame, black screen
    d.rounded_rectangle([1 * SS, 1 * SS, 35 * SS - 1, 35 * SS - 1], radius=7 * SS, fill=235)
    d.rounded_rectangle([3 * SS, 3 * SS, 33 * SS - 1, 33 * SS - 1], radius=5 * SS, fill=0)
    sm = smile_mask()
    fit = 26 * SS
    scale = fit / max(sm.size)
    sm = sm.resize((int(sm.size[0] * scale), int(sm.size[1] * scale)), Image.LANCZOS)
    big.paste(sm, ((N * SS - sm.size[0]) // 2, (N * SS - sm.size[1]) // 2))
    return big.resize((N, N), Image.LANCZOS)


def main():
    preview = None
    if "--preview" in sys.argv:
        preview = sys.argv[sys.argv.index("--preview") + 1]
    plat, icon = platform_image(), icon_image()
    to_pocket_bin(plat, os.path.join(DIST, "Platforms", "_images", "tamagotchi.bin"))
    to_pocket_bin(icon, os.path.join(DIST, "Cores", "Gorek.TamagotchiColor", "icon.bin"))
    if preview:
        os.makedirs(preview, exist_ok=True)
        plat.save(os.path.join(preview, "platform.png"))
        icon.resize((144, 144), Image.NEAREST).save(os.path.join(preview, "icon.png"))
    print("wrote platform image and core icon")


if __name__ == "__main__":
    main()
