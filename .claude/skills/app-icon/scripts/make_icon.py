#!/usr/bin/env python3
"""Generátor ikon v štýle Timecode Logger / Rundown Companion / Vimeo Viewer.

Rozloženie (1024 px): zaoblená farebná dlaždica s gradientom, biela karta so symbolom,
pod kartou plná biela čiara (1. riadok) a 2. riadok = biely text alebo kratšia priesvitná čiara.
Výstup: icon_1024.png, icon.icns (macOS), icon.ico (Windows), preview.png.
"""
import argparse, os, sys
from PIL import Image, ImageDraw, ImageFont, ImageOps, ImageFilter, ImageChops

SS = 2                    # supersampling
W = 1024 * SS
# Proporcie namerané z ikony Timecode Logger (súradnice v 1024 px)
TILE = (100, 100, 923, 923); TILE_R = 186
CARD = (213, 295, 810, 605); CARD_R = 46
LINE1 = (213, 660, 810, 715)          # plná biela čiara
LINE2 = (213, 745, 629, 800)          # kratšia čiara / riadok textu
LINE_R = 27

# Logo Vimeo „V“ (Bézierove krivky)
V_START = (108, 326)
V_CURVES = [((130,312),(160,280),(185,268)),((200,262),(212,268),(212,285)),((212,330),(225,380),(240,410)),
            ((246,418),(254,414),(262,400)),((285,360),(290,330),(262,326)),((270,300),(300,268),(335,268)),
            ((365,268),(378,290),(370,320)),((355,390),(280,460),(230,492)),((215,502),(196,496),(192,480)),
            ((180,430),(160,360),(148,345)),((140,336),(128,330),(118,338)),((110,343),(102,334),(108,326))]

def sc(v): return int(round(v * SS))
def rgb(h): h = h.lstrip('#'); return tuple(int(h[i:i+2], 16) for i in (0, 2, 4))
def font(bold, size):
    for p in (['/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf', '/System/Library/Fonts/Supplemental/Arial Bold.ttf']
              if bold else ['/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf', '/System/Library/Fonts/Supplemental/Arial.ttf']):
        if os.path.exists(p): return ImageFont.truetype(p, size)
    return ImageFont.load_default()

def gradient(c1, c2, angle):
    g = Image.linear_gradient('L').resize((W, W)).rotate(angle, resample=Image.BICUBIC)
    return Image.composite(Image.new('RGBA', (W, W), rgb(c2) + (255,)), Image.new('RGBA', (W, W), rgb(c1) + (255,)), g)

def bez(p0, p1, p2, p3, n=40):
    return [((1-t)**3*p0[0]+3*(1-t)**2*t*p1[0]+3*(1-t)*t*t*p2[0]+t**3*p3[0],
             (1-t)**3*p0[1]+3*(1-t)**2*t*p1[1]+3*(1-t)*t*t*p2[1]+t**3*p3[1]) for t in [i/n for i in range(n+1)]]

def symbol_mask(spec):
    """Vráti masku symbolu (L) orezanú na obsah."""
    if spec == 'vimeo-v':
        pts, cur = [], V_START
        for c1, c2, e in V_CURVES:
            pts += [(x*4, y*4) for x, y in bez(cur, c1, c2, e)]; cur = e
        m = Image.new('L', (2000, 2400), 0); ImageDraw.Draw(m).polygon(pts, fill=255)
    elif spec.startswith('text:'):
        t = spec[5:]; f = font(True, 400)
        m = Image.new('L', (400 * (len(t) + 1), 700), 0); ImageDraw.Draw(m).text((50, 50), t, font=f, fill=255)
    elif spec.startswith('image:'):
        im = Image.open(spec[6:]).convert('RGBA'); m = im.split()[3]
        if m.getextrema() == (255, 255):           # bez priehľadnosti → tmavé pixely sú symbol
            m = ImageOps.invert(im.convert('L'))
    else:
        sys.exit(f'Neznámy symbol: {spec}')
    return m.crop(m.getbbox())

def build(a):
    img = Image.new('RGBA', (W, W), (0, 0, 0, 0))
    # tieň dlaždice
    sh = Image.new('RGBA', (W, W), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([sc(TILE[0]), sc(TILE[1] + 12), sc(TILE[2]), sc(TILE[3] + 12)], radius=sc(TILE_R), fill=(0, 30, 60, 70))
    img.alpha_composite(sh.filter(ImageFilter.GaussianBlur(sc(12))))
    tile = Image.new('L', (W, W), 0); ImageDraw.Draw(tile).rounded_rectangle([sc(v) for v in TILE], radius=sc(TILE_R), fill=255)
    img.paste(gradient(a.tile[0], a.tile[1], 45), (0, 0), tile)
    # biela karta s jemným tieňom
    cm = Image.new('L', (W, W), 0); ImageDraw.Draw(cm).rounded_rectangle([sc(v) for v in CARD], radius=sc(CARD_R), fill=255)
    csh = ImageChops.offset(cm, 0, sc(12)).filter(ImageFilter.GaussianBlur(sc(18)))
    clear = Image.new('RGBA', (W, W), (0, 0, 0, 0))
    img.alpha_composite(Image.composite(Image.new('RGBA', (W, W), (0, 45, 95, 70)), clear, csh))
    img.alpha_composite(Image.composite(Image.new('RGBA', (W, W), (255, 255, 255, 255)), clear, cm))
    # symbol v karte (nikdy nepresahuje kartu)
    s = symbol_mask(a.symbol)
    cw, ch = (CARD[2] - CARD[0]) * a.symbol_scale, (CARD[3] - CARD[1]) * a.symbol_scale
    k = min(cw / s.width, ch / s.height)
    s = s.resize((max(1, sc(s.width * k)), max(1, sc(s.height * k))), Image.LANCZOS)
    sm = Image.new('L', (W, W), 0)
    sm.paste(s, (sc((CARD[0] + CARD[2]) / 2 + a.symbol_dx) - s.width // 2, sc((CARD[1] + CARD[3]) / 2) - s.height // 2))
    img.alpha_composite(Image.composite(gradient(a.color[0], a.color[1], 30), clear, sm))
    d = ImageDraw.Draw(img)
    if a.dot:
        r = 21; cx, cy = CARD[2] - 60, CARD[1] + 59      # ako v Timecode Loggeri
        d.ellipse([sc(cx - r), sc(cy - r), sc(cx + r), sc(cy + r)], fill=rgb(a.dot) + (255,))
    # 1. riadok: plná biela čiara
    d.rounded_rectangle([sc(v) for v in LINE1], radius=sc(LINE_R), fill=(255, 255, 255, 255))
    # 2. riadok: biely text alebo kratšia priesvitná čiara
    if a.text:
        bold_part, _, light_part = a.text.partition(' ')
        fb, fl = font(True, sc(a.font_size)), font(False, sc(a.font_size)); sp = sc(a.font_size * 0.18)
        def w(t, f): b = d.textbbox((0, 0), t, font=f); return b[2] - b[0]
        nb = d.textbbox((0, 0), 'N', font=fb); y = sc((LINE2[1] + LINE2[3]) / 2) - (nb[3] - nb[1]) / 2 - nb[1]
        x = sc(LINE2[0] + 4)
        for i, chr_ in enumerate(bold_part):
            if i == 0 and a.mirror_first:
                gw = w(chr_, fb); g = Image.new('RGBA', (gw + sc(20), sc(a.font_size * 2.2)), (0, 0, 0, 0))
                ImageDraw.Draw(g).text((-nb[0], 0), chr_, font=fb, fill=(255, 255, 255, 255))
                img.alpha_composite(ImageOps.mirror(g).crop((sc(20), 0, gw + sc(20), g.height)), (int(x), int(y)))
            else:
                d.text((x, y), chr_, font=fb, fill=(255, 255, 255, 255))
            x += w(chr_, fb) + sp
        x += sc(a.font_size * 0.4) - sp
        for chr_ in light_part:
            d.text((x, y), chr_, font=fl, fill=(255, 255, 255, 255)); x += w(chr_, fl) + sp
    else:
        d.rounded_rectangle([sc(v) for v in LINE2], radius=sc(LINE_R), fill=(255, 255, 255, 120))
    return img.resize((1024, 1024), Image.LANCZOS)

def main():
    p = argparse.ArgumentParser()
    p.add_argument('--symbol', default='vimeo-v', help='vimeo-v | text:10:00 | image:cesta.png')
    p.add_argument('--color', nargs=2, default=['#FFA014', '#FF6800'], help='gradient symbolu (2 farby)')
    p.add_argument('--tile', nargs=2, default=['#6EE0FF', '#0C80CE'], help='gradient dlaždice (svetlá, tmavá)')
    p.add_argument('--text', default='NUNEZ NFE', help='2. riadok; prázdny = priesvitná čiara')
    p.add_argument('--mirror-first', action='store_true', help='zrkadlovo otočené prvé písmeno (logo NUNEZ)')
    p.add_argument('--font-size', type=float, default=60)
    p.add_argument('--symbol-scale', type=float, default=0.70, help='podiel karty, ktorý môže symbol zabrať')
    p.add_argument('--symbol-dx', type=float, default=8)
    p.add_argument('--dot', help='farba bodky v rohu karty, napr. #FF3B30')
    p.add_argument('--compare', help='referenčná ikona na porovnanie vedľa seba')
    p.add_argument('--out', default='icon_out')
    a = p.parse_args()
    os.makedirs(a.out, exist_ok=True)
    icon = build(a)
    icon.save(f'{a.out}/icon_1024.png')
    icon.save(f'{a.out}/icon.icns', sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    icon.crop((96, 96, 928, 928)).resize((1024, 1024), Image.LANCZOS).save(
        f'{a.out}/icon.ico', sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
    pv = Image.new('RGBA', (620 if a.compare else 310, 310), (236, 236, 240, 255))
    x = 5
    if a.compare:
        pv.alpha_composite(Image.open(a.compare).convert('RGBA').resize((300, 300), Image.LANCZOS), (5, 5)); x = 315
    pv.alpha_composite(icon.resize((300, 300), Image.LANCZOS), (x, 5))
    pv.save(f'{a.out}/preview.png')
    print('Hotovo:', ', '.join(f'{a.out}/{n}' for n in ('icon_1024.png', 'icon.icns', 'icon.ico', 'preview.png')))

if __name__ == '__main__':
    main()
