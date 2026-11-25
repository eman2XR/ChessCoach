"""Draws the three layers of the app icon: walnut, a brass ring, and a cream knight."""
from PIL import Image, ImageDraw, ImageFont, ImageFilter
import random, math, sys
S = 1024
out = sys.argv[1]
back = Image.new("RGB", (S, S))
d = ImageDraw.Draw(back)
for y in range(S):
    t = y / S
    d.line([(0, y), (S, y)], fill=(int(92 * (1 - t) + 36 * t), int(56 * (1 - t) + 20 * t), int(33 * (1 - t) + 12 * t)))
random.seed(4)
grain = Image.new("L", (S, S), 0)
gd = ImageDraw.Draw(grain)
for _ in range(140):
    y = random.uniform(0, S); amp = random.uniform(4, 18); ph = random.uniform(0, 6.28)
    gd.line([(x, y + amp * math.sin(x / 170 + ph)) for x in range(0, S + 8, 8)], fill=random.randint(18, 46), width=random.choice([1, 2, 2, 3]))
grain = grain.filter(ImageFilter.GaussianBlur(1.2))
back = Image.composite(Image.new("RGB", (S, S), (20, 10, 5)), back, grain)
glow = Image.new("L", (S, S), 0)
ImageDraw.Draw(glow).ellipse([S * 0.18, S * 0.05, S * 0.82, S * 0.62], fill=70)
glow = glow.filter(ImageFilter.GaussianBlur(120))
back = Image.composite(Image.new("RGB", (S, S), (212, 168, 97)), back, glow)
back.save(out + "/back.png")
mid = Image.new("RGBA", (S, S), (0, 0, 0, 0))
md = ImageDraw.Draw(mid)
md.ellipse([S * 0.17, S * 0.17, S * 0.83, S * 0.83], outline=(212, 168, 97, 255), width=26)
md.ellipse([S * 0.205, S * 0.205, S * 0.795, S * 0.795], outline=(150, 110, 56, 200), width=6)
mid.save(out + "/middle.png")
font = ImageFont.truetype("/System/Library/Fonts/Apple Symbols.ttf", 560)
front = Image.new("RGBA", (S, S), (0, 0, 0, 0))
glyph = "♞"
box = ImageDraw.Draw(front).textbbox((0, 0), glyph, font=font)
w, h = box[2] - box[0], box[3] - box[1]
pos = ((S - w) / 2 - box[0], (S - h) / 2 - box[1] - 10)
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).text((pos[0] + 10, pos[1] + 16), glyph, font=font, fill=(0, 0, 0, 150))
front = Image.alpha_composite(front, shadow.filter(ImageFilter.GaussianBlur(14)))
ImageDraw.Draw(front).text(pos, glyph, font=font, fill=(247, 237, 217, 255))
front.save(out + "/front.png")
preview = Image.alpha_composite(Image.alpha_composite(back.convert("RGBA"), mid), front)
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).ellipse([0, 0, S, S], fill=255)
circle = Image.new("RGBA", (S, S), (0, 0, 0, 0))
circle.paste(preview, (0, 0), mask)
circle.resize((400, 400)).save(out + "/preview.png")
