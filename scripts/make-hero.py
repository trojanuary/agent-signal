# Builds docs/images/menubar-context.png (frame 3 below) from the demo screenshots in
# docs/images (made with `AgentSignal snapshot`, see CONTRIBUTING.md). Needs Pillow.
#   python3 scripts/make-hero.py docs/images
# Uses the Inter font if it's installed, otherwise Helvetica.
import sys
from PIL import Image, ImageDraw, ImageFont, ImageFilter
img = sys.argv[1]  # docs/images folder
W, H = 1000, 740
S = 2  # screenshots are @2x
def F(size, w='SemiBold'):
    for path in [f'/usr/share/fonts/opentype/inter/Inter-{w}.otf', f'Inter-{w}.otf', '/System/Library/Fonts/Helvetica.ttc']:
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            pass
    return ImageFont.load_default(size)

def load(name, scale=1.0):
    im = Image.open(f'{img}/{name}').convert('RGBA')
    return im.resize((int(im.width / S * scale * 1.0), int(im.height / S * scale)), Image.LANCZOS)

def desktop():
    bg = Image.new('RGBA', (W, H))
    d = ImageDraw.Draw(bg)
    for y in range(H):  # plain slate wallpaper, like the hero's
        t = y / H
        d.line([(0, y), (W, y)], fill=(int(82 + 34 * t), int(98 + 34 * t), int(118 + 32 * t), 255))
    # menu bar
    d.rectangle([0, 0, W, 34], fill=(30, 34, 48, 235))
    d.text((18, 8), '', font=F(16), fill='white')
    d.text((44, 8), 'Ghostty   Shell   Edit   View   Window', font=F(15, 'Medium'), fill=(235, 235, 240))
    d.text((W - 150, 8), 'Thu 9:41 AM', font=F(15, 'Medium'), fill=(235, 235, 240))
    return bg

ICON_X = W - 250

def menubar_icon(bg, alert):
    if alert:  # the real "needs you" label: menubar-icon.png, a screenshot of the triangle and its count
        icon = load('menubar-icon.png')
        bg.alpha_composite(icon, (ICON_X, (34 - icon.height) // 2))
    else:
        d = ImageDraw.Draw(bg)  # the plain traffic light icon
        d.rounded_rectangle([ICON_X + 8, 5, ICON_X + 18, 29], 4, outline=(235, 235, 240), width=2)
        for y in (9, 15, 21):
            d.ellipse([ICON_X + 10, y, ICON_X + 16, y + 6], fill=(235, 235, 240))

def shadowed(bg, im, pos):
    sh = Image.new('RGBA', (im.width + 60, im.height + 60), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([30, 36, im.width + 30, im.height + 36], 16, fill=(0, 0, 0, 120))
    sh = sh.filter(ImageFilter.GaussianBlur(14))
    bg.alpha_composite(sh, (pos[0] - 30, pos[1] - 30))
    mask = Image.new('L', im.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, im.width - 1, im.height - 1], 14, fill=255)
    from PIL import ImageChops
    im = im.copy(); im.putalpha(ImageChops.multiply(mask, im.getchannel('A')))
    bg.alpha_composite(im, pos)

def caption(bg, step, text):
    d = ImageDraw.Draw(bg)
    d.rounded_rectangle([40, H - 92, 40 + 46, H - 46], 23, fill=(255, 159, 67))
    d.text((40 + 23, H - 69), str(step), font=F(24, 'Bold'), fill=(30, 30, 40), anchor='mm')
    d.text((104, H - 69), text, font=F(28), fill='white', anchor='lm')

def frame(step, text, alert=True, popover=None, banner=False):
    bg = desktop()
    menubar_icon(bg, alert)
    if popover:
        im = load(popover, 0.88)
        x = min(ICON_X + 14 - (im.width // 2 if 'details' not in popover else int(im.width * 0.78)), W - im.width - 16)
        shadowed(bg, im, (x, 44))
    if banner:
        n = load('notification.png', 1.15)
        shadowed(bg, n, (W - n.width - 20, 48))
    caption(bg, step, text)
    return bg.convert('RGB')

frames = [
    (frame(1, 'Agents run in your terminals and apps', alert=False), 1600),
    (frame(2, 'One needs you or finishes: a pop-up and a badge', banner=True), 2400),
    (frame(3, "Click the icon: who's waiting, working and done", popover='popover-agents.png'), 3200),
    (frame(4, 'Click a card for details, then Open to jump there', popover='popover-details.png'), 3000),
    (frame(5, 'Every account\'s 5-hour and weekly limits', popover='popover-usage.png'), 3000),
]
frames[2][0].save(f'{img}/menubar-context.png', optimize=True)
