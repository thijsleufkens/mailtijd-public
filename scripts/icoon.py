"""Tekent het app-icoon van Mailtijd: envelop + klok op een petrol-turquoise verloop.

Gebruik: python scripts/icoon.py   (vereist Pillow)
Schrijft App/Shared/Assets.xcassets/AppIcon.appiconset/ (iOS 1024 + macOS-maten).
"""
import json
import math
import os
from PIL import Image, ImageDraw, ImageFilter

S = 4096  # overbemonsterd; schalen naar 1024 geeft gladde randen
KLOK = (12, 74, 104, 255)  # donker petrol, de bovenkleur van het verloop
OUT = os.path.join(os.path.dirname(__file__), "..", "App", "Shared", "Assets.xcassets", "AppIcon.appiconset")


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def gradient(size):
    top, bottom = (12, 74, 104), (38, 170, 178)
    img = Image.new("RGB", (size, size))
    px = img.load()
    for y in range(size):
        for x in range(size):
            t = (x * 0.35 + y * 0.65) / size
            px[x, y] = lerp(top, bottom, min(1, max(0, t)))
    return img


def artwork(size):
    base = gradient(size // 8).resize((size, size), Image.BICUBIC).convert("RGBA")
    # zachte lichtvlek linksboven voor diepte
    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse((-size * 0.25, -size * 0.35, size * 0.75, size * 0.45), fill=(255, 255, 255, 46))
    glow = glow.filter(ImageFilter.GaussianBlur(size * 0.08))
    base = Image.alpha_composite(base, glow)

    d = ImageDraw.Draw(base)
    # envelop
    w, h = size * 0.60, size * 0.42
    cx, cy = size * 0.47, size * 0.53
    x0, y0, x1, y1 = cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2
    r = size * 0.055
    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle((x0, y0 + size * 0.025, x1, y1 + size * 0.025), r, fill=(0, 30, 45, 90))
    base = Image.alpha_composite(base, shadow.filter(ImageFilter.GaussianBlur(size * 0.025)))
    d = ImageDraw.Draw(base)
    d.rounded_rectangle((x0, y0, x1, y1), r, fill=(255, 255, 255, 255))
    # klep
    lw = int(size * 0.028)
    flap = [(x0 + r * 0.6, y0 + r * 0.5), (cx, cy + h * 0.08), (x1 - r * 0.6, y0 + r * 0.5)]
    d.line(flap, fill=(150, 205, 214, 255), width=lw, joint="curve")
    # klok rechtsonder over de envelop; donker petrol, zodat hij niet als notificatiebadge leest
    kr = size * 0.17
    kx, ky = x1 - size * 0.02, y1 - size * 0.03
    ring = size * 0.022
    d.ellipse((kx - kr - ring, ky - kr - ring, kx + kr + ring, ky + kr + ring), fill=(255, 255, 255, 255))
    d.ellipse((kx - kr, ky - kr, kx + kr, ky + kr), fill=KLOK)
    hw = int(size * 0.026)
    d.line([(kx, ky), (kx, ky - kr * 0.62)], fill=(255, 255, 255, 255), width=hw)
    ang = math.radians(35)
    d.line([(kx, ky), (kx + kr * 0.5 * math.cos(ang), ky + kr * 0.5 * math.sin(ang))], fill=(255, 255, 255, 255), width=hw)
    d.ellipse((kx - hw * 0.9, ky - hw * 0.9, kx + hw * 0.9, ky + hw * 0.9), fill=(255, 255, 255, 255))
    return base


def rounded_mac(img):
    """macOS-variant: afgerond vierkant met marge, zoals de systeemiconen."""
    size = img.size[0]
    inset = int(size * 0.1)
    inner = img.resize((size - 2 * inset, size - 2 * inset), Image.LANCZOS)
    mask = Image.new("L", inner.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, inner.size[0] - 1, inner.size[1] - 1), int(inner.size[0] * 0.225), fill=255)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    sh = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle((inset, inset + size * 0.012, size - inset, size - inset + size * 0.012), int(inner.size[0] * 0.225), fill=(0, 0, 0, 70))
    out = Image.alpha_composite(out, sh.filter(ImageFilter.GaussianBlur(size * 0.012)))
    out.paste(inner, (inset, inset), mask)
    return out


def main():
    os.makedirs(OUT, exist_ok=True)
    art = artwork(S)
    ios = art.resize((1024, 1024), Image.LANCZOS).convert("RGB")
    ios.save(os.path.join(OUT, "icoon-ios-1024.png"))
    mac_big = rounded_mac(art.resize((2048, 2048), Image.LANCZOS))
    images = [{"filename": "icoon-ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}]
    for pt in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = pt * scale
            name = f"icoon-mac-{px}.png"
            mac_big.resize((px, px), Image.LANCZOS).save(os.path.join(OUT, name))
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{pt}x{pt}"})
    with open(os.path.join(OUT, "Contents.json"), "w") as f:
        json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2)
    ios.resize((256, 256), Image.LANCZOS).save("/tmp/mailtijd-icoon-voorbeeld.png")


if __name__ == "__main__":
    main()
