"""Builds the textures for Numbian's wooden chess set from its photo texture.

The board uses the photo as it is. Each piece's UVs sit inside one square of the photo, so the piece textures are
the photo with every square replaced by a light square (maple) or a dark square (sapele), giving all light pieces
and all dark pieces the same wood. Roughness is kept high for a satin, not glossy, finish.

Usage: python3 -I tools/textures/make_wood_set.py <source textures dir> <extracted model textures dir>
"""
import sys
from pathlib import Path

import numpy as np
from PIL import Image

OUT = Path(__file__).resolve().parents[2] / "RealChess/Resources/ChessSet/Textures"
SIZE = 2048
# The playing area of the photo, in UV units: the first square starts here and squares are this wide.
GRID_ORIGIN = 0.0625
GRID_CELL = 0.1097


def cells(image):
    """Yields (row, column, crop) for each square of the photo, trimmed away from the dark grid lines."""
    width, height = image.size
    for row in range(8):
        for column in range(8):
            left = (GRID_ORIGIN + column * GRID_CELL + GRID_CELL * 0.12) * width
            top = (GRID_ORIGIN + row * GRID_CELL + GRID_CELL * 0.12) * height
            side = GRID_CELL * 0.76 * width
            yield row, column, image.crop((int(left), int(top), int(left + side), int(top + side)))


def filled(crop, size):
    """A texture covered with copies of `crop`, one per square of the photo's grid, mirrored so edges meet."""
    cell = int(GRID_CELL * size) + 2
    tile = crop.resize((cell, cell), Image.LANCZOS)
    canvas = Image.new("RGB", (size, size))
    start = int(GRID_ORIGIN * size) - cell
    for i, y in enumerate(range(start, size, cell - 2)):
        for j, x in enumerate(range(start, size, cell - 2)):
            piece = tile.transpose(Image.FLIP_LEFT_RIGHT) if j % 2 else tile
            canvas.paste(piece.transpose(Image.FLIP_TOP_BOTTOM) if i % 2 else piece, (x, y))
    return canvas


def main():
    source, extracted = Path(sys.argv[1]), Path(sys.argv[2])
    photo = Image.open(source / "tex1.jpeg").convert("RGB")
    squares = list(cells(photo))
    brightness = sorted(((np.asarray(c, np.float32).mean(), r, k, c) for r, k, c in squares), key=lambda item: item[0])
    light = brightness[-5][3]
    dark = brightness[len(brightness) // 4][3]

    photo.resize((SIZE, SIZE), Image.LANCZOS).save(OUT / "woodset_board_basecolor.jpg", quality=92)
    Image.open(source / "tex1_NRM.png").convert("RGB").resize((SIZE, SIZE), Image.LANCZOS).save(OUT / "woodset_board_normal.jpg", quality=92)
    Image.open(extracted / "tex1_OCC.png").convert("L").resize((SIZE, SIZE), Image.LANCZOS).convert("RGB").save(OUT / "woodset_board_ao.png")
    # Semi-gloss varnish: fairly rough overall, a little smoother where the photo's specular map is bright (the inlays).
    specular = np.asarray(Image.open(source / "tex1_SPEC.png").convert("L").resize((SIZE, SIZE), Image.LANCZOS), np.float32) / 255
    roughness = np.clip(0.62 - 0.22 * specular, 0.35, 0.7)
    Image.fromarray((roughness * 255).astype(np.uint8)).convert("RGB").save(OUT / "woodset_board_roughness.png")

    warm = Image.fromarray(np.clip(np.asarray(light, np.float32) * np.array([1.0, 0.94, 0.84]), 0, 255).astype(np.uint8))
    filled(warm, SIZE).save(OUT / "woodset_pieces_white_basecolor.jpg", quality=92)
    darker = Image.fromarray((np.asarray(dark, np.float32) * 0.72).astype(np.uint8))
    filled(darker, SIZE).save(OUT / "woodset_pieces_black_basecolor.jpg", quality=92)
    print("wrote board and piece textures to", OUT)


if __name__ == "__main__":
    main()
