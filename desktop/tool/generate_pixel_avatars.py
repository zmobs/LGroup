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


def pirate_hat(draw: ImageDraw.ImageDraw, hat=(52, 46, 66, 255), trim=(214, 178, 86, 255)) -> None:
    polygon(draw, [(4, 11), (8, 5), (16, 2), (24, 5), (28, 11), (23, 8), (9, 8)], K)
    polygon(draw, [(6, 10), (10, 6), (16, 3), (22, 6), (26, 10), (22, 7), (10, 7)], hat)
    rect(draw, (10, 7, 22, 8), trim)
    rect(draw, (15, 5, 17, 6), W)
    rect(draw, (15, 8, 17, 9), W)


def knight_helmet(draw: ImageDraw.ImageDraw, steel=(172, 180, 196, 255), steel_d=(124, 132, 150, 255)) -> None:
    ellipse(draw, (8, 2, 23, 14), K)
    ellipse(draw, (9, 3, 22, 13), steel)
    rect(draw, (8, 7, 9, 14), K)
    rect(draw, (22, 7, 23, 14), K)
    rect(draw, (10, 4, 21, 8), steel_d)
    rect(draw, (10, 8, 21, 9), K)
    polygon(draw, [(15, 1), (17, 1), (20, 5), (12, 5)], (208, 60, 66, 255))


def crown(draw: ImageDraw.ImageDraw, gold=(250, 210, 88, 255), gem=(214, 68, 86, 255)) -> None:
    polygon(draw, [(9, 6), (8, 1), (12, 4), (14, 0), (16, 4), (20, 1), (19, 6)], K)
    polygon(draw, [(10, 5), (9, 2), (12, 4), (14, 1), (16, 4), (19, 2), (18, 5)], gold)
    rect(draw, (14, 4, 16, 5), gem)


def fedora(draw: ImageDraw.ImageDraw, hat=(128, 96, 68, 255), dark=(96, 68, 46, 255)) -> None:
    ellipse(draw, (5, 6, 26, 10), K)
    ellipse(draw, (6, 6, 25, 9), hat)
    ellipse(draw, (9, 1, 22, 8), K)
    ellipse(draw, (10, 2, 21, 7), hat)
    rect(draw, (10, 5, 21, 6), dark)


def straw_hat(draw: ImageDraw.ImageDraw, straw=(236, 204, 118, 255), band=(196, 72, 66, 255)) -> None:
    ellipse(draw, (4, 6, 27, 11), K)
    ellipse(draw, (5, 6, 26, 10), straw)
    ellipse(draw, (9, 1, 22, 8), K)
    ellipse(draw, (10, 2, 21, 7), straw)
    rect(draw, (10, 5, 21, 6), band)


def aviator_cap(draw: ImageDraw.ImageDraw, cap=(126, 84, 52, 255)) -> None:
    ellipse(draw, (8, 1, 23, 10), K)
    ellipse(draw, (9, 2, 22, 9), cap)
    rect(draw, (8, 8, 23, 10), K)
    rect(draw, (9, 8, 22, 9), cap)
    rect(draw, (10, 3, 14, 5), K)
    rect(draw, (17, 3, 21, 5), K)
    rect(draw, (11, 3, 13, 4), (170, 216, 238, 255))
    rect(draw, (18, 3, 20, 4), (170, 216, 238, 255))


def fire_helmet(draw: ImageDraw.ImageDraw) -> None:
    ellipse(draw, (7, 2, 24, 13), K)
    ellipse(draw, (8, 3, 23, 12), (214, 68, 58, 255))
    rect(draw, (5, 10, 26, 12), K)
    rect(draw, (6, 10, 25, 11), (232, 190, 70, 255))
    rect(draw, (13, 0, 18, 4), K)
    rect(draw, (14, 1, 17, 3), (232, 190, 70, 255))
    rect(draw, (15, 5, 16, 8), (232, 190, 70, 255))


def police_cap(draw: ImageDraw.ImageDraw, cap=(52, 68, 118, 255)) -> None:
    ellipse(draw, (8, 2, 23, 10), K)
    ellipse(draw, (9, 3, 22, 9), cap)
    rect(draw, (6, 8, 25, 10), K)
    rect(draw, (7, 8, 24, 9), cap)
    rect(draw, (10, 6, 21, 7), (232, 190, 70, 255))
    rect(draw, (14, 3, 17, 5), (232, 190, 70, 255))


def headphones(draw: ImageDraw.ImageDraw, band=(64, 62, 80, 255), cup=(220, 84, 92, 255)) -> None:
    rect(draw, (9, 0, 22, 1), band)
    rect(draw, (7, 1, 9, 3), band)
    rect(draw, (22, 1, 24, 3), band)
    rect(draw, (5, 9, 8, 16), K)
    rect(draw, (23, 9, 26, 16), K)
    rect(draw, (6, 10, 7, 15), cup)
    rect(draw, (24, 10, 25, 15), cup)


def cowboy_hat(draw: ImageDraw.ImageDraw, hat=(150, 106, 68, 255), band=(86, 56, 38, 255)) -> None:
    ellipse(draw, (3, 6, 28, 11), K)
    ellipse(draw, (4, 7, 27, 10), hat)
    polygon(draw, [(9, 8), (10, 2), (14, 1), (18, 1), (21, 2), (22, 8)], K)
    polygon(draw, [(10, 7), (11, 3), (14, 2), (18, 2), (20, 3), (21, 7)], hat)
    rect(draw, (10, 6, 21, 7), band)
    polygon(draw, [(9, 8), (5, 6), (9, 6)], hat)
    polygon(draw, [(22, 8), (26, 6), (22, 6)], hat)


def sailor_cap(draw: ImageDraw.ImageDraw) -> None:
    ellipse(draw, (8, 2, 23, 10), K)
    ellipse(draw, (9, 3, 22, 9), W)
    rect(draw, (7, 8, 24, 10), K)
    rect(draw, (8, 8, 23, 9), (56, 92, 168, 255))
    rect(draw, (14, 5, 17, 6), (56, 92, 168, 255))


def sun_hat(draw: ImageDraw.ImageDraw, straw=(224, 190, 116, 255), band=(92, 142, 92, 255)) -> None:
    ellipse(draw, (3, 7, 28, 12), K)
    ellipse(draw, (4, 7, 27, 11), straw)
    ellipse(draw, (9, 1, 22, 8), K)
    ellipse(draw, (10, 2, 21, 7), straw)
    rect(draw, (10, 5, 21, 6), band)


def astronaut_helmet(draw: ImageDraw.ImageDraw) -> None:
    ellipse(draw, (5, 0, 26, 21), K)
    ellipse(draw, (6, 1, 25, 20), (44, 54, 82, 255))
    ellipse(draw, (8, 3, 23, 18), (58, 72, 106, 255))
    rect(draw, (8, 19, 23, 21), K)
    rect(draw, (9, 20, 22, 20), (200, 208, 220, 255))


def samurai_helmet(draw: ImageDraw.ImageDraw, plate=(64, 52, 72, 255), trim=(232, 190, 70, 255)) -> None:
    ellipse(draw, (7, 1, 24, 12), K)
    ellipse(draw, (8, 2, 23, 11), plate)
    rect(draw, (9, 4, 22, 5), trim)
    polygon(draw, [(10, 3), (5, 0), (9, 6), (13, 5)], trim)
    polygon(draw, [(21, 3), (26, 0), (22, 6), (18, 5)], trim)
    rect(draw, (8, 8, 9, 17), K)
    rect(draw, (22, 8, 23, 17), K)
    rect(draw, (8, 8, 9, 16), plate)
    rect(draw, (22, 8, 23, 16), plate)
    rect(draw, (15, 6, 16, 9), trim)


def cap_side(draw: ImageDraw.ImageDraw, cap=(58, 66, 88, 255)) -> None:
    ellipse(draw, (8, 2, 23, 10), K)
    ellipse(draw, (9, 3, 22, 9), cap)
    ellipse(draw, (6, 5, 12, 10), K)
    ellipse(draw, (7, 6, 11, 9), cap)
    rect(draw, (14, 6, 17, 8), (250, 250, 255, 255))


def hair_bun(draw: ImageDraw.ImageDraw, hair, skin=SKIN) -> None:
    hair_short(draw, hair, skin)
    ellipse(draw, (12, 0, 19, 5), K)
    ellipse(draw, (13, 1, 18, 4), hair)


def avatar_pirate() -> Image.Image:
    image, draw = canvas()
    body(draw, (150, 46, 54, 255), (118, 34, 44, 255), collar=W)
    face(draw, SKIN, SKIN_D)
    hair_long(draw, HAIR_BLACK)
    pirate_hat(draw)
    eyes(draw)
    rect(draw, (11, 10, 14, 13), K)
    rect(draw, (9, 9, 13, 10), K)
    rect(draw, (23, 14, 23, 15), (255, 214, 96, 255))
    return image


def avatar_knight() -> Image.Image:
    image, draw = canvas()
    body(draw, (176, 184, 200, 255), (132, 140, 158, 255), collar=(196, 62, 70, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BROWN)
    knight_helmet(draw)
    eyes(draw)
    rect(draw, (15, 26, 16, 30), (232, 190, 70, 255))
    return image


def avatar_princess() -> Image.Image:
    image, draw = canvas()
    body(draw, (238, 152, 190, 255), (206, 116, 158, 255), collar=(250, 214, 110, 255))
    face(draw, SKIN_PALE, SKIN_D)
    hair_long(draw, HAIR_BLONDE, SKIN_PALE)
    crown(draw)
    eyes(draw, blush=(240, 150, 170, 200))
    rect(draw, (12, 25, 13, 25), (250, 214, 110, 255))
    rect(draw, (19, 25, 20, 25), (250, 214, 110, 255))
    return image


def avatar_detective() -> Image.Image:
    image, draw = canvas()
    body(draw, (150, 114, 78, 255), (118, 86, 56, 255), collar=(232, 220, 196, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BROWN)
    fedora(draw)
    eyes(draw, eye_color=(70, 96, 88, 255))
    rect(draw, (12, 23, 13, 29), (118, 86, 56, 255))
    rect(draw, (19, 23, 20, 29), (118, 86, 56, 255))
    rect(draw, (15, 29, 16, 30), (232, 190, 70, 255))
    return image


def avatar_farmer() -> Image.Image:
    image, draw = canvas()
    body(draw, (76, 116, 178, 255), (54, 90, 146, 255), collar=(236, 220, 178, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BLONDE)
    straw_hat(draw)
    eyes(draw, blush=(232, 150, 140, 190))
    rect(draw, (10, 25, 21, 26), (236, 220, 178, 255))
    rect(draw, (15, 26, 16, 30), (236, 220, 178, 255))
    return image


def avatar_pilot() -> Image.Image:
    image, draw = canvas()
    body(draw, (48, 74, 128, 255), (34, 56, 102, 255), collar=W)
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BROWN)
    aviator_cap(draw)
    eyes(draw)
    polygon(draw, [(10, 25), (16, 27), (10, 29), (12, 27)], (232, 190, 70, 255))
    rect(draw, (15, 26, 16, 30), (232, 190, 70, 255))
    return image


def avatar_firefighter() -> Image.Image:
    image, draw = canvas()
    body(draw, (54, 58, 76, 255), (38, 42, 58, 255), collar=(232, 190, 70, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BLACK)
    fire_helmet(draw)
    eyes(draw)
    rect(draw, (8, 25, 22, 26), (232, 190, 70, 255))
    rect(draw, (8, 29, 22, 30), (232, 190, 70, 255))
    return image


def avatar_police() -> Image.Image:
    image, draw = canvas()
    body(draw, (56, 82, 138, 255), (40, 62, 112, 255), collar=(248, 248, 252, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BLACK)
    police_cap(draw)
    eyes(draw)
    rect(draw, (15, 23, 16, 27), (248, 248, 252, 255))
    rect(draw, (14, 24, 17, 25), (232, 190, 70, 255))
    rect(draw, (10, 27, 11, 28), (232, 190, 70, 255))
    rect(draw, (20, 27, 21, 28), (232, 190, 70, 255))
    return image


def avatar_teacher() -> Image.Image:
    image, draw = canvas()
    body(draw, (94, 146, 118, 255), (70, 118, 94, 255), collar=W)
    face(draw, SKIN_PALE, SKIN_D)
    hair_long(draw, HAIR_BROWN, SKIN_PALE)
    eyes(draw, eye_color=(70, 96, 88, 255))
    glasses(draw)
    rect(draw, (10, 26, 21, 27), (196, 72, 66, 255))
    rect(draw, (14, 26, 17, 30), (196, 72, 66, 255))
    return image


def avatar_musician() -> Image.Image:
    image, draw = canvas()
    body(draw, (112, 76, 158, 255), (86, 56, 128, 255), collar=(250, 214, 110, 255))
    face(draw, SKIN_BROWN, SKIN_DARK)
    hair_short(draw, HAIR_BLACK, SKIN_BROWN)
    eyes(draw)
    headphones(draw)
    rect(draw, (10, 26, 21, 27), (250, 214, 110, 255))
    rect(draw, (15, 27, 16, 30), (250, 214, 110, 255))
    return image


def avatar_dancer() -> Image.Image:
    image, draw = canvas()
    body(draw, (108, 196, 196, 255), (78, 166, 170, 255), collar=(250, 188, 208, 255))
    face(draw, SKIN_PALE, SKIN_D)
    hair_bun(draw, HAIR_BROWN, SKIN_PALE)
    eyes(draw, blush=(240, 150, 170, 200))
    rect(draw, (9, 27, 22, 28), (250, 188, 208, 255))
    rect(draw, (11, 29, 20, 30), (250, 188, 208, 255))
    return image


def avatar_monk() -> Image.Image:
    image, draw = canvas()
    body(draw, (222, 130, 58, 255), (190, 104, 44, 255), collar=(250, 214, 110, 255))
    face(draw, SKIN, SKIN_D)
    eyes(draw, eye_color=(70, 60, 56, 255))
    rect(draw, (15, 7, 16, 8), (214, 68, 86, 255))
    rect(draw, (10, 24, 21, 25), (250, 214, 110, 255))
    return image


def avatar_astronaut() -> Image.Image:
    image, draw = canvas()
    body(draw, (236, 238, 246, 255), (196, 200, 214, 255), collar=(70, 110, 188, 255))
    astronaut_helmet(draw)
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BROWN)
    eyes(draw)
    rect(draw, (13, 24, 18, 27), (70, 110, 188, 255))
    rect(draw, (14, 25, 15, 26), (232, 190, 70, 255))
    rect(draw, (16, 25, 17, 26), (214, 68, 66, 255))
    rect(draw, (19, 26, 21, 27), (120, 126, 140, 255))
    return image


def avatar_cowboy() -> Image.Image:
    image, draw = canvas()
    body(draw, (186, 70, 66, 255), (150, 52, 48, 255), collar=(236, 196, 120, 255))
    face(draw, SKIN_BROWN, SKIN_DARK)
    hair_short(draw, HAIR_BROWN, SKIN_BROWN)
    cowboy_hat(draw)
    eyes(draw)
    rect(draw, (13, 22, 18, 23), (236, 196, 120, 255))
    rect(draw, (15, 26, 16, 29), (232, 190, 70, 255))
    return image


def avatar_sailor() -> Image.Image:
    image, draw = canvas()
    body(draw, (246, 246, 252, 255), (214, 216, 228, 255), collar=(56, 92, 168, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BLONDE)
    sailor_cap(draw)
    eyes(draw, blush=(232, 150, 140, 180))
    rect(draw, (12, 24, 13, 30), (56, 92, 168, 255))
    rect(draw, (18, 24, 19, 30), (56, 92, 168, 255))
    rect(draw, (15, 25, 16, 28), (196, 72, 66, 255))
    return image


def avatar_gardener() -> Image.Image:
    image, draw = canvas()
    body(draw, (132, 162, 92, 255), (104, 134, 70, 255), collar=(248, 232, 178, 255))
    face(draw, SKIN, SKIN_D)
    hair_long(draw, HAIR_RED)
    sun_hat(draw)
    eyes(draw, blush=(232, 150, 140, 190))
    rect(draw, (14, 24, 17, 27), (250, 214, 110, 255))
    rect(draw, (15, 23, 16, 24), (250, 150, 180, 255))
    rect(draw, (15, 27, 16, 30), (94, 146, 118, 255))
    return image


def avatar_photographer() -> Image.Image:
    image, draw = canvas()
    body(draw, (150, 136, 116, 255), (118, 106, 90, 255), collar=(90, 120, 156, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BLACK)
    cap_side(draw)
    eyes(draw)
    rect(draw, (11, 23, 20, 28), K)
    rect(draw, (12, 24, 19, 27), (84, 88, 104, 255))
    ellipse(draw, (14, 24, 17, 27), (170, 216, 238, 255))
    rect(draw, (12, 22, 14, 23), K)
    rect(draw, (18, 24, 19, 25), W)
    return image


def avatar_gamer() -> Image.Image:
    image, draw = canvas()
    body(draw, (96, 72, 148, 255), (70, 52, 116, 255), collar=(232, 190, 70, 255))
    face(draw, SKIN_PALE, SKIN_D)
    hair_spiky(draw, HAIR_BLACK)
    headphones(draw, cup=(88, 196, 196, 255))
    eyes(draw, eye_color=(70, 96, 88, 255))
    rect(draw, (20, 15, 22, 18), (64, 62, 80, 255))
    rect(draw, (12, 26, 19, 27), (88, 196, 196, 255))
    rect(draw, (15, 26, 16, 29), W)
    return image


def avatar_samurai() -> Image.Image:
    image, draw = canvas()
    body(draw, (62, 74, 110, 255), (42, 52, 82, 255), collar=(214, 178, 86, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_BLACK)
    samurai_helmet(draw)
    eyes(draw)
    rect(draw, (10, 25, 12, 26), (214, 178, 86, 255))
    rect(draw, (19, 25, 21, 26), (214, 178, 86, 255))
    rect(draw, (15, 26, 16, 30), (214, 178, 86, 255))
    return image


def avatar_scientist() -> Image.Image:
    image, draw = canvas()
    body(draw, (240, 242, 250, 255), (204, 208, 222, 255), collar=(70, 110, 188, 255))
    face(draw, SKIN, SKIN_D)
    hair_short(draw, HAIR_GRAY)
    eyes(draw, eye_color=(70, 96, 88, 255))
    glasses(draw, lens=(150, 210, 238, 255))
    rect(draw, (10, 27, 14, 30), (150, 210, 238, 255))
    rect(draw, (12, 26, 13, 27), (150, 210, 238, 255))
    rect(draw, (14, 28, 14, 29), (70, 110, 188, 255))
    rect(draw, (19, 25, 21, 27), (196, 72, 66, 255))
    rect(draw, (20, 27, 20, 28), (196, 72, 66, 255))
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
    "pirate": avatar_pirate,
    "knight": avatar_knight,
    "princess": avatar_princess,
    "detective": avatar_detective,
    "farmer": avatar_farmer,
    "pilot": avatar_pilot,
    "firefighter": avatar_firefighter,
    "police": avatar_police,
    "teacher": avatar_teacher,
    "musician": avatar_musician,
    "dancer": avatar_dancer,
    "monk": avatar_monk,
    "astronaut": avatar_astronaut,
    "cowboy": avatar_cowboy,
    "sailor": avatar_sailor,
    "gardener": avatar_gardener,
    "photographer": avatar_photographer,
    "gamer": avatar_gamer,
    "samurai": avatar_samurai,
    "scientist": avatar_scientist,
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
