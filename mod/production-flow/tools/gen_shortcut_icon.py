"""Generate the shortcut bar icons: the toolbar icon's crossing flows in the dark
glyph style of the base game's shortcuts (#1d1d1d, one mipmap beside the image).
Run from anywhere; needs Pillow. The coloured icon.png stays with the top-left
button and the cell shortcut, so the two shortcuts are easy to tell apart."""
from pathlib import Path
from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parents[1] / 'graphics'
INK, SCALE = (29, 29, 29, 255), 8
CLEAR = INK[:3] + (0,)
# All shapes use a 24-unit grid, so straight edges land on whole pixels at 24 px.
BARS = [(2, 2), (20, 2)]  # x, width; full height
# y at the source, y at the target, thickness, gap cut into what lies below
RIBBONS = [(4, 11, 4, 0), (11, 4, 4, 1.5), (17, 17, 3, 0)]


def draw(size):
    unit = size * SCALE / 24
    image = Image.new('RGBA', (size * SCALE,) * 2, CLEAR)
    pen = ImageDraw.Draw(image)

    def ribbon(start, end, thickness, fill):
        steps = [i / 64 for i in range(65)]
        middle = [((4 + 16 * t) * unit, (start + (end - start) * (3 * t * t - 2 * t ** 3)) * unit) for t in steps]
        pen.polygon(middle + [(x, y + thickness * unit) for x, y in reversed(middle)], fill=fill)

    for start, end, thickness, gap in RIBBONS:
        if gap:
            ribbon(start - gap, end - gap, thickness + 2 * gap, CLEAR)
        ribbon(start, end, thickness, INK)
    for x, width in BARS:
        pen.rectangle((x * unit, 2 * unit, (x + width) * unit - 1, 22 * unit - 1), fill=INK)
    return image.resize((size, size), Image.BOX)


for size in (56, 24):
    sheet = Image.new('RGBA', (size * 3 // 2, size), CLEAR)
    sheet.paste(draw(size), (0, 0))
    sheet.paste(draw(size // 2), (size, 0))
    sheet.save(OUT / f'shortcut-x{size}.png')
