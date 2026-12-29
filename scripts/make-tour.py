# Builds docs/images/menubar-tour.png: the menu bar icon with the popover's three tabs (Agents,
# Projects, Usage) side by side under it. Inputs are the demo screenshots in docs/images
# (popover-agents.png, popover-projects.png, popover-usage.png, @2x) and menubar-icon.png.
#   python3 scripts/make-tour.py docs/images
# Needs Pillow. Uses SF Pro if it's installed, otherwise Pillow's default font.
import sys
from PIL import Image, ImageDraw, ImageFont, ImageFilter, ImageChops

img = sys.argv[1]
SCALE = 0.8            # popovers are drawn at 80% of their @2x size
CROP = 1096            # rows of each popover to keep: Agents ends after its last working card, the others are shorter
GAP, MENU, TOP = 64, 56, 196
TABS = [
    ('popover-agents.png', 'Agents', "Who's waiting, working and done"),
    ('popover-projects.png', 'Projects', 'Every project and its agents'),
    ('popover-usage.png', 'Usage', "Every account's limits and resets"),
]

def font(size, weight='Semibold'):
    try:
        f = ImageFont.truetype('/System/Library/Fonts/SFNS.ttf', size)
        try:
            f.set_variation_by_name(weight)
        except Exception:
            pass
        return f
    except OSError:
        return ImageFont.load_default(size)

def popover(name):
    im = Image.open(f'{img}/{name}').convert('RGBA')
    im = im.crop((0, 0, 840, min(CROP, im.height)))
    im = im.resize((int(im.width * SCALE), int(im.height * SCALE)), Image.LANCZOS)
    mask = Image.new('L', im.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, im.width - 1, im.height - 1], 18, fill=255)
    im.putalpha(ImageChops.multiply(mask, im.getchannel('A')))
    return im

pops = [popover(n) for n, _, _ in TABS]
pw, ph = pops[0].size
W = len(pops) * pw + (len(pops) + 1) * GAP
H = TOP + ph + 40
bg = Image.new('RGBA', (W, H))
d = ImageDraw.Draw(bg)
for y in range(H):  # plain slate wallpaper, like the hero's
    t = y / H
    d.line([(0, y), (W, y)], fill=(int(82 + 34 * t), int(98 + 34 * t), int(118 + 32 * t), 255))

# menu bar with the real AgentSignal label: needs-you triangle and the count of things waiting
d.rectangle([0, 0, W, MENU], fill=(24, 27, 38, 240))
d.text((40, MENU // 2), 'Terminal    Shell    Edit    View    Window', font=font(26, 'Medium'), fill=(230, 232, 240), anchor='lm')
d.text((W - 40, MENU // 2), 'Thu 9:41 AM', font=font(26, 'Medium'), fill=(230, 232, 240), anchor='rm')
icon = Image.open(f'{img}/menubar-icon.png').convert('RGBA')
ix = W - 40 - 200 - icon.width
iy = (MENU - icon.height) // 2
glow = Image.new('RGBA', bg.size, (0, 0, 0, 0))   # the highlight macOS draws behind an open item
ImageDraw.Draw(glow).rounded_rectangle([ix - 14, 6, ix + icon.width + 14, MENU - 6], 10, fill=(255, 255, 255, 50))
bg.alpha_composite(glow)
bg.alpha_composite(icon, (ix, iy))

# a line from the icon fanning out to the three tabs
hub = (ix + icon.width // 2, MENU + 4)
for i, (_, label, sub) in enumerate(TABS):
    x = GAP + i * (pw + GAP)
    cx = x + pw // 2
    lines = Image.new('RGBA', bg.size, (0, 0, 0, 0))
    ImageDraw.Draw(lines).line([hub, (hub[0], MENU + 34), (cx, MENU + 34), (cx, TOP - 96)], fill=(255, 255, 255, 90), width=3, joint='curve')
    bg.alpha_composite(lines)
    d.text((cx, TOP - 66), label, font=font(42, 'Bold'), fill='white', anchor='mm')
    d.text((cx, TOP - 24), sub, font=font(26, 'Medium'), fill=(226, 231, 238), anchor='mm')
    # shadow, then the popover
    sh = Image.new('RGBA', (pw + 80, pops[i].height + 80), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([40, 50, pw + 40, pops[i].height + 40], 26, fill=(0, 0, 0, 110))
    bg.alpha_composite(sh.filter(ImageFilter.GaussianBlur(18)), (x - 40, TOP - 40))
    bg.alpha_composite(pops[i], (x, TOP))

bg.convert('RGB').save(f'{img}/menubar-tour.png', optimize=True)
print(f'Wrote {img}/menubar-tour.png ({W}×{H})')
