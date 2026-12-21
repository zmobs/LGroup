"""Generate the built-in 32x32 humanoid pixel avatars used by the avatar picker.

Run from the repository root:

    python tool/generate_pixel_avatars.py

The output is a 32x32 PNG per avatar with a transparent background: the
Flutter client renders it at integer multiples with nearest-neighbour
filtering, so it stays crisp on every DPI. Keep ids stable once released --
they are persisted in `terminals.avatar` / `users.avatar` and in the server
whitelist (`server/src/shared.ts`).
"""

from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "assets" / "avatars" / "pixel"
PREVIEW = ROOT / "doc" / "pixel-avatars-preview.png"

SIZE = 32

# Shared palette.
K = (34, 30, 46, 255)  # outline
W = (250, 250, 255, 255)  # eye white / highlight
BLACK = (52, 48, 66, 255)

SKIN = (247, 205, 168, 255)
SKIN_D = (222, 170, 133, 255)
SKIN_DARK = (176, 122, 90, 255)
SKIN_PALE = (255, 224, 196, 255)
SKIN_BROWN = (190, 132, 94, 255)

HAIR_BLACK = (58, 52, 66, 255)
HAIR_BROWN = (128, 84, 52, 255)
HAIR_BLONDE = (232, 190, 96, 255)
HAIR_RED = (196, 82, 58, 255)
HAIR_PINK = (232, 112, 158, 255)
HAIR_GRAY = (176, 182, 198, 255)

T = (0, 0, 0, 0)  # transparent


def canvas() -> tuple[Image.Image, ImageDraw.ImageDraw]:
    image = Image.new("RGBA", (SIZE, SIZE), T)
    return image, ImageDraw.Draw(image)


def rect(draw: ImageDraw.ImageDraw, box, color) -> None:
    draw.rectangle(box, fill=color)


def ellipse(draw: ImageDraw.ImageDraw, box, color) -> None:
    draw.ellipse(box, fill=color)


def polygon(draw: ImageDraw.ImageDraw, points, color) -> None:
    draw.polygon(points, fill=color)


def body(
    draw: ImageDraw.ImageDraw,
    shirt,
    shirt_dark,
    skin=SKIN,
    collar=None,
) -> None:
    """Shoulders + torso of a bust portrait, with a neck and collar."""
    # neck sits behind the torso top
    rect(draw, (14, 18, 17, 23), skin)
    rect(draw, (13, 18, 13, 22), K)
    rect(draw, (18, 18, 18, 22), K)
    # torso silhouette
    polygon(draw, [(3, 31), (4, 26), (9, 22), (22, 22), (27, 26), (28, 31)], K)
    polygon(draw, [(4, 31), (5, 27), (10, 23), (21, 23), (26, 27), (27, 31)], shirt)
    # simple shading under the collar
    polygon(draw, [(10, 23), (21, 23), (24, 26), (7, 26)], shirt_dark)
    # collar
    if collar is not None:
        polygon(draw, [(13, 22), (15, 26), (17, 22)], collar)
        polygon(draw, [(18, 22), (16, 26), (14, 22)], collar)


def face(draw: ImageDraw.ImageDraw, skin=SKIN, shadow=SKIN_D) -> None:
    """Head outline + skin, drawn on top of the torso."""
    ellipse(draw, (8, 2, 23, 20), K)
    ellipse(draw, (9, 3, 22, 19), skin)
    # soft cheek shading on the right
    ellipse(draw, (17, 11, 22, 18), shadow)
    ellipse(draw, (9, 3, 22, 18), skin)


def eyes(
    draw: ImageDraw.ImageDraw,
    eye_color=BLACK,
    y: int = 11,
    blush=None,
) -> None:
    # eye whites
    rect(draw, (11, y, 13, y + 2), W)
    rect(draw, (18, y, 20, y + 2), W)
    # pupils
    rect(draw, (12, y, 13, y + 1), eye_color)
    rect(draw, (18, y, 19, y + 1), eye_color)
    # brows
    rect(draw, (11, y - 2, 13, y - 2), K)
    rect(draw, (18, y - 2, 20, y - 2), K)
    # mouth
    rect(draw, (14, y + 5, 17, y + 5), K)
    if blush is not None:
        rect(draw, (10, y + 3, 11, y + 4), blush)
        rect(draw, (20, y + 3, 21, y + 4), blush)


def hair_short(draw: ImageDraw.ImageDraw, hair, skin=SKIN) -> None:
    ellipse(draw, (8, 1, 23, 14), K)
    ellipse(draw, (9, 2, 22, 13), hair)
    # fringe carved back to skin so the face shows
    ellipse(draw, (10, 6, 21, 19), skin)
    # sideburns
    rect(draw, (8, 7, 9, 13), hair)
    rect(draw, (22, 7, 23, 13), hair)


def hair_long(draw: ImageDraw.ImageDraw, hair, skin=SKIN) -> None:
    hair_short(draw, hair, skin)
    rect(draw, (7, 8, 9, 21), K)
    rect(draw, (22, 8, 24, 21), K)
    rect(draw, (8, 8, 9, 20), hair)
    rect(draw, (22, 8, 23, 20), hair)


def hair_spiky(draw: ImageDraw.ImageDraw, hair) -> None:
    ellipse(draw, (8, 3, 23, 13), hair)
    polygon(draw, [(8, 7), (6, 1), (11, 5)], hair)
    polygon(draw, [(11, 5), (12, 0), (16, 4)], hair)
    polygon(draw, [(16, 4), (18, 0), (20, 5)], hair)
    polygon(draw, [(20, 5), (25, 1), (23, 8)], hair)
    polygon(draw, [(8, 6), (7, 2), (11, 5)], K, )
    rect(draw, (9, 8, 9, 13), hair)
    rect(draw, (22, 8, 22, 13), hair)


def hair_mohawk(draw: ImageDraw.ImageDraw, hair) -> None:
    # shaved sides, only a strip of stubble; keep the face clear
    rect(draw, (8, 7, 9, 12), (150, 132, 132, 255))
    rect(draw, (22, 7, 23, 12), (150, 132, 132, 255))
    polygon(draw, [(13, 6), (14, 0), (17, 0), (18, 6)], K)
    polygon(draw, [(14, 6), (15, 1), (16, 1), (17, 6)], hair)


def beanie(draw: ImageDraw.ImageDraw, cap, cap_dark) -> None:
    ellipse(draw, (8, 1, 23, 11), K)
    ellipse(draw, (9, 2, 22, 10), cap)
    rect(draw, (7, 6, 24, 8), K)
    rect(draw, (8, 6, 23, 7), cap_dark)
    rect(draw, (15, 1, 16, 2), cap_dark)


def chef_hat(draw: ImageDraw.ImageDraw) -> None:
    ellipse(draw, (14, 0, 19, 4), K)
    ellipse(draw, (9, 0, 15, 5), K)
    ellipse(draw, (17, 0, 23, 5), K)
    ellipse(draw, (15, 1, 18, 3), W)
    ellipse(draw, (10, 1, 14, 4), W)
    ellipse(draw, (18, 1, 22, 4), W)
    rect(draw, (9, 4, 23, 8), K)
    rect(draw, (10, 5, 22, 8), W)


def wizard_hat(draw: ImageDraw.ImageDraw, hat, hat_dark) -> None:
    polygon(draw, [(16, 0), (24, 13), (8, 13)], K)
    polygon(draw, [(16, 2), (22, 12), (10, 12)], hat)
    polygon(draw, [(16, 2), (20, 9), (12, 12)], hat_dark)
    rect(draw, (6, 12, 25, 14), K)
    rect(draw, (7, 12, 24, 13), hat)
    rect(draw, (15, 5, 17, 6), (255, 230, 130, 255))


def glasses(draw: ImageDraw.ImageDraw, frame=K, lens=(180, 220, 240, 255)) -> None:
    rect(draw, (10, 10, 14, 14), frame)
    rect(draw, (17, 10, 21, 14), frame)
    rect(draw, (11, 11, 13, 13), lens)
    rect(draw, (18, 11, 20, 13), lens)
    rect(draw, (14, 11, 17, 11), frame)


def hood_and_mask(draw: ImageDraw.ImageDraw, hood, mask) -> None:
    ellipse(draw, (7, 1, 24, 20), K)
    ellipse(draw, (8, 2, 23, 19), hood)
    ellipse(draw, (10, 5, 21, 17), (32, 30, 40, 255))
    rect(draw, (10, 12, 21, 17), mask)
    # eye slits
    rect(draw, (11, 10, 13, 11), W)
    rect(draw, (18, 10, 20, 11), W)
    rect(draw, (12, 10, 13, 10), K)
    rect(draw, (18, 10, 19, 10), K)


def headband(draw: ImageDraw.ImageDraw, color, skin=SKIN) -> None:
    rect(draw, (8, 7, 23, 9), K)
    rect(draw, (9, 7, 22, 8), color)
    # trailing tails
    polygon(draw, [(7, 8), (3, 11), (4, 13), (9, 9)], K)
    polygon(draw, [(7, 9), (4, 11), (5, 12), (9, 9)], color)


def avatar_explorer() -> Image.Image:
    image, draw = canvas()
    body(draw, (78, 148, 108, 255), (58, 122, 86, 255), collar=(232, 200, 150, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BROWN)
    beanie(draw, (206, 150, 92, 255), (170, 112, 62, 255))
    eyes(draw, BLUSH := (232, 150, 140, 200))
    return image


def avatar_hero() -> Image.Image:
    image, draw = canvas()
    body(draw, (90, 140, 220, 255), (62, 108, 186, 255), collar=(240, 220, 120, 255))
    face(draw, SKIN, SKIN_D)
    hair_spiky(draw, HAIR_BLONDE)
    eyes(draw)
    # small scar
    rect(draw, (10, 14, 10, 15), SKIN_DARK)
    return image


def avatar_wizard() -> Image.Image:
    image, draw = canvas()
    body(draw, (120, 96, 196, 255), (94, 72, 164, 255), collar=(215, 205, 245, 255))
    face(draw, SKIN_PALE, SKIN_D)
    hair_long(draw, HAIR_GRAY, SKIN_PALE)
    wizard_hat(draw, (96, 74, 168, 255), (70, 54, 132, 255))
    eyes(draw)
    # beard
    polygon(draw, [(11, 16), (21, 16), (19, 22), (16, 25), (13, 22)], W)
    rect(draw, (15, 16, 17, 16), SKIN_PALE)
    return image


def avatar_ninja() -> Image.Image:
    image, draw = canvas()
    body(draw, (58, 62, 82, 255), (42, 46, 62, 255), collar=(150, 40, 52, 255))
    face(draw, SKIN, SKIN_D)
    hood_and_mask(draw, (54, 58, 76, 255), (38, 42, 56, 255))
    eyes(draw)
    return image


def avatar_chef() -> Image.Image:
    image, draw = canvas()
    body(draw, (238, 238, 244, 255), (208, 208, 220, 255), collar=(214, 96, 96, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BLACK)
    chef_hat(draw)
    eyes(draw, blush=(232, 150, 140, 190))
    return image


def avatar_doctor() -> Image.Image:
    image, draw = canvas()
    body(draw, (96, 200, 196, 255), (66, 168, 164, 255), collar=(248, 248, 252, 255))
    face(draw, SKIN_BROWN, SKIN_DARK)
    hair_short(draw, HAIR_BLACK, SKIN_BROWN)
    eyes(draw)
    # stethoscope
    rect(draw, (11, 22, 11, 27), (210, 214, 224, 255))
    rect(draw, (20, 22, 20, 27), (210, 214, 224, 255))
    ellipse(draw, (9, 26, 13, 30), (180, 186, 198, 255))
    rect(draw, (15, 22, 16, 24), (120, 126, 140, 255))
    return image


def avatar_athlete() -> Image.Image:
    image, draw = canvas()
    body(draw, (240, 140, 74, 255), (212, 112, 54, 255), collar=(250, 250, 255, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BLACK)
    headband(draw, (232, 72, 72, 255))
    eyes(draw, blush=(232, 150, 140, 190))
    # jersey number
    rect(draw, (15, 26, 16, 30), (250, 250, 255, 255))
    return image


def avatar_punk() -> Image.Image:
    image, draw = canvas()
    body(draw, (74, 72, 90, 255), (52, 50, 66, 255), collar=(196, 82, 58, 255))
    face(draw, SKIN_PALE, SKIN_D)
    hair_mohawk(draw, HAIR_PINK)
    eyes(draw)
    # earring
    rect(draw, (23, 14, 23, 15), (255, 214, 96, 255))
    # jacket studs
    rect(draw, (9, 26, 9, 26), (220, 220, 230, 255))
    rect(draw, (22, 26, 22, 26), (220, 220, 230, 255))
    return image


def avatar_artist() -> Image.Image:
    image, draw = canvas()
    body(draw, (226, 204, 120, 255), (200, 176, 96, 255), collar=(150, 60, 70, 255))
    face(draw, SKIN, SKIN_D)
    hair_long(draw, HAIR_RED)
    # beret
    ellipse(draw, (8, 1, 24, 11), K)
    ellipse(draw, (9, 2, 23, 10), (170, 60, 70, 255))
    ellipse(draw, (12, 1, 21, 6), (196, 84, 92, 255))
    rect(draw, (15, 0, 16, 1), (170, 60, 70, 255))
    eyes(draw, blush=(232, 150, 140, 190))
    return image


def avatar_scholar() -> Image.Image:
    image, draw = canvas()
    body(draw, (150, 116, 88, 255), (122, 92, 68, 255), collar=(220, 220, 228, 255))
    face(draw, SKIN_PALE, SKIN_D)
    hair_short(draw, HAIR_BROWN, SKIN_PALE)
    eyes(draw, eye_color=(70, 96, 88, 255))
    glasses(draw)
    return image


AVATARS = {
    "explorer": avatar_explorer,
    "hero": avatar_hero,
    "wizard": avatar_wizard,
    "ninja": avatar_ninja,
    "chef": avatar_chef,
    "doctor": avatar_doctor,
    "athlete": avatar_athlete,
    "punk": avatar_punk,
    "artist": avatar_artist,
    "scholar": avatar_scholar,
}


def write_preview() -> None:
    """Write a contact sheet of the avatars next to the docs."""
    scale = 6
    cols = 5
    gap = 4
    cell = SIZE * scale
    rows = (len(AVATARS) + cols - 1) // cols
    sheet = Image.new(
        "RGBA",
        (cols * cell + (cols + 1) * gap, rows * cell + (rows + 1) * gap),
        (30, 30, 42, 255),
    )
    for index, factory in enumerate(AVATARS.values()):
        x = gap + (index % cols) * (cell + gap)
        y = gap + (index // cols) * (cell + gap)
        sheet.alpha_composite(factory().resize((cell, cell), Image.NEAREST), (x, y))
    sheet.save(PREVIEW, optimize=True)
    print(f"wrote {PREVIEW}")


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    for name, factory in AVATARS.items():
        image = factory()
        assert image.size == (SIZE, SIZE), f"{name}: {image.size}"
        image.save(OUT / f"{name}.png", optimize=True)
        print(f"wrote {OUT / f'{name}.png'}")
    write_preview()


if __name__ == "__main__":
    main()
