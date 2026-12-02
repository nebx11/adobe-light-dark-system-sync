"""Builds assets/icon.png and assets/icon.ico: a rounded square split dark/light
with a pen nib whose halves are inverted. Run: python assets/make_icon.py"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageChops

S = 1024                      # draw big, downsample for smooth edges
DARK, LIGHT = (30, 30, 32, 255), (244, 244, 246, 255)
here = Path(__file__).parent


def mask(draw_fn):
    m = Image.new("L", (S, S), 0)
    draw_fn(ImageDraw.Draw(m))
    return m


def half(m, side):
    h = Image.new("L", (S, S), 0)
    ImageDraw.Draw(h).rectangle([0, 0, S // 2 - 1, S] if side == "left" else [S // 2, 0, S, S], fill=255)
    return ImageChops.multiply(m, h)


# background tile
tile = mask(lambda d: d.rounded_rectangle([40, 40, S - 40, S - 40], radius=230, fill=255))

# pen nib: body minus breather hole and slit
def nib_body(d):
    d.polygon([(372, 236), (652, 236), (712, 300), (744, 500), (512, 868),
               (280, 500), (312, 300)], fill=255)
nib = mask(nib_body)
cut = mask(lambda d: (d.ellipse([462, 470, 562, 570], fill=255),
                      d.polygon([(500, 540), (524, 540), (516, 868), (508, 868)], fill=255)))
nib = ImageChops.subtract(nib, cut)
# collar band across the top of the nib
band = mask(lambda d: d.rectangle([312, 300, 712, 336], fill=255))
nib = ImageChops.subtract(nib, ImageChops.multiply(band, nib))

img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
img.paste(DARK, mask=half(tile, "left"))
img.paste(LIGHT, mask=half(tile, "right"))
img.paste(LIGHT, mask=half(nib, "left"))
img.paste(DARK, mask=half(nib, "right"))

# thin outline so the light half stays visible on white backgrounds
outline = ImageChops.subtract(tile, mask(lambda d: d.rounded_rectangle([52, 52, S - 52, S - 52], radius=218, fill=255)))
img.paste((120, 120, 124, 255), mask=half(outline, "right"))

img.resize((512, 512), Image.LANCZOS).save(here / "icon.png")
sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
img.resize((256, 256), Image.LANCZOS).save(here / "icon.ico", sizes=[(s, s) for s in sizes])
print("wrote", here / "icon.png", here / "icon.ico")
