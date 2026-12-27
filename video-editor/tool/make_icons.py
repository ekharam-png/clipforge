"""Makes the app icons of Windows, Mac, Android and the website from
design/icon.svg. Needs Pillow and a Chromium (CHROMIUM=path).
Run in video-editor: python3 tool/make_icons.py"""
import io, os, subprocess, tempfile
from PIL import Image

SVG = open('design/icon.svg', encoding='utf-8').read()


def draw(round_corners, scale):
    """1024 px; [scale]: how much of the picture the icon fills."""
    svg = SVG if round_corners else SVG.replace(' rx="228"', '')
    side = round(1024 * scale)
    with tempfile.TemporaryDirectory() as d:
        page, out = os.path.join(d, 'i.html'), os.path.join(d, 'i.png')
        with open(page, 'w', encoding='utf-8') as f:
            f.write('<style>*{margin:0}body{width:1024px;height:1024px;display:grid;'
                    'place-items:center}svg{width:%dpx;height:%dpx}</style>%s' % (side, side, svg))
        subprocess.run([os.environ.get('CHROMIUM', '/opt/pw-browsers/chromium'), '--headless',
                        '--no-sandbox', '--window-size=1024,1024', '--default-background-color=00000000',
                        '--screenshot=' + out, 'file://' + page], check=True, capture_output=True)
        return Image.open(io.BytesIO(open(out, 'rb').read())).convert('RGBA')


def save(image, path, side):
    image.resize((side, side), Image.LANCZOS).save(path, optimize=True)


full, mac, square = draw(True, 1), draw(True, 0.805), draw(False, 1)
full.save('windows/runner/resources/app_icon.ico',
          sizes=[(n, n) for n in (16, 20, 24, 32, 40, 48, 64, 128, 256)])
for n in (16, 32, 64, 128, 256, 512, 1024):
    save(mac, f'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_{n}.png', n)
for name, n in (('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)):
    save(full, f'android/app/src/main/res/mipmap-{name}/ic_launcher.png', n)
web = '../web/app/'
save(full, web + 'icon.png', 256)
save(square.convert('RGB'), web + 'apple-icon.png', 180)
full.save(web + 'favicon.ico', sizes=[(16, 16), (32, 32), (48, 48)])
