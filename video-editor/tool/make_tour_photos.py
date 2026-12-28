"""Draws the sample photos of the photo tour (assets/tour/photo_*.jpg).

Everything is drawn here: no real place and no person. Run in video-editor:
python3 tool/make_tour_photos.py   (needs Pillow and numpy)

With a folder behind it, twelve such photos go there instead: the shoot that
the website's pictures of the Photos page show
(integration_test/photos_pictures_test.dart).
"""
import math
import os
import sys
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

W, H = 1500, 1000
SHOOT = sys.argv[1] if len(sys.argv) > 1 else None
rng = np.random.default_rng(7)


def sky(top, bottom, horizon):
    t = np.clip(np.arange(H) / (H * horizon), 0, 1)[:, None, None]
    a = np.array(top)[None, None] * (1 - t) + np.array(bottom)[None, None] * t
    return np.repeat(a, W, axis=1)


def ridge(base, high, seed):
    r = np.random.default_rng(seed)
    x = np.arange(W)
    y = np.full(W, base * H)
    for k in range(1, 8):
        y -= high * H / k * np.sin(x * k * r.uniform(1.2, 2.2) * 2 * math.pi / W + r.uniform(0, 6)) * .5
    return y


def layer(img, line, color):
    d = ImageDraw.Draw(img)
    d.polygon([(0, H)] + [(int(x), float(y)) for x, y in enumerate(line)] + [(W, H)], fill=color)


def finish(img, name):
    a = np.asarray(img.filter(ImageFilter.GaussianBlur(.8))).astype(float)
    a += rng.normal(0, 3, a.shape)
    Image.fromarray(np.clip(a, 0, 255).astype('uint8')).save(
        os.path.join(SHOOT or 'assets/tour', f'{name}.jpg'),
        quality=90 if SHOOT else 72, optimize=True)


def picture(name, top, bottom, sun, layers, water=None):
    a = sky(top, bottom, .7)
    if sun:
        x, y, r, color = sun
        yy, xx = np.mgrid[0:H, 0:W]
        dist = np.hypot(xx - x * W, yy - y * H)
        glow = np.clip(1 - dist / (r * 7), 0, 1)[..., None] ** 2
        disc = np.clip((r - dist) / 3, 0, 1)[..., None]
        a = a + (np.array(color) - a) * np.maximum(glow * .7, disc)
    img = Image.fromarray(np.clip(a, 0, 255).astype('uint8'))
    for base, high, seed, color in layers:
        layer(img, ridge(base, high, seed), color)
    if water:
        level, tint = water
        top_part = img.crop((0, int(H * (2 * level - 1)), W, int(H * level))).transpose(Image.FLIP_TOP_BOTTOM)
        top_part = top_part.filter(ImageFilter.GaussianBlur(5))
        wet = Image.blend(top_part, Image.new('RGB', top_part.size, tint), .35)
        img.paste(wet, (0, int(H * level)))
    return finish(img, name)


if not SHOOT:
    picture('photo_1', (58, 92, 150), (255, 196, 140), (.68, .5, 34, (255, 240, 205)),
            [(.62, .16, 3, (92, 88, 128)), (.7, .1, 5, (58, 58, 92))], (.74, (40, 48, 84)))
    picture('photo_2', (70, 140, 210), (205, 230, 245), None,
            [(.55, .2, 11, (120, 148, 172)), (.66, .12, 12, (78, 122, 92)), (.8, .08, 14, (52, 92, 58))])
    picture('photo_3', (34, 30, 62), (196, 92, 110), (.3, .58, 46, (255, 190, 150)),
            [(.66, .12, 21, (66, 38, 74)), (.8, .1, 22, (34, 22, 46))])
    picture('photo_4', (150, 160, 172), (214, 214, 210), None,
            [(.5, .18, 31, (150, 158, 166)), (.63, .14, 32, (112, 122, 126)), (.78, .1, 33, (74, 84, 84))])
else:
    os.makedirs(SHOOT, exist_ok=True)
    skies = [
        ((58, 92, 150), (255, 196, 140), (.68, .5, 34, (255, 240, 205))),
        ((70, 140, 210), (205, 230, 245), None),
        ((34, 30, 62), (196, 92, 110), (.3, .58, 46, (255, 190, 150))),
        ((150, 160, 172), (214, 214, 210), None),
    ]
    lands = [
        [(92, 88, 128), (58, 58, 92)],
        [(112, 134, 104), (78, 122, 92), (52, 92, 58)],
        [(66, 38, 74), (34, 22, 46)],
        [(150, 158, 166), (112, 122, 126), (74, 84, 84)],
    ]
    for n in range(12):
        k = [1, 0, 2, 3][n % 4]
        top, bottom, sun = skies[k]
        if sun:
            sun = ((sun[0] + n * .17) % .8 + .1, *sun[1:])
        colors = lands[k]
        layers = [(.55 + .13 * i, .19 - .05 * i, 100 + n * 7 + i, c)
                  for i, c in enumerate(colors)]
        picture(f'DSC_{4101 + n}', top, bottom, sun, layers,
                (.76, (40, 48, 84)) if k == 0 else None)
