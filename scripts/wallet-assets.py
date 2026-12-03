#!/usr/bin/env python3
"""
Images fixes de la carte Apple Wallet (fonction serveur « wallet ») : icône et logo monochrome FlashMiam.
Lit icon-1024.png et réécrit web/supabase/functions/wallet/assets.ts. À relancer si l'icône change :
    python3 scripts/wallet-assets.py
Demande Pillow (pip install pillow).
"""
import base64, io, os
from PIL import Image
repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
src = Image.open(repo + '/icon-1024.png').convert('RGB')
W, H = src.size
# Glyphe monochrome : l'épingle (orange) et les couverts (noirs) pleins, l'assiette et le fond transparents
crop = src.crop((int(W*0.25), int(H*0.135), int(W*0.75), int(H*0.81)))
px = crop.load()
cw, ch = crop.size
alpha = Image.new('L', crop.size)
ap = alpha.load()
for y in range(ch):
    for x in range(cw):
        r, g, b = px[x, y]
        orange = max(0.0, min(1.0, (r - g) / 175.0))
        lum = 0.299*r + 0.587*g + 0.114*b
        dark = max(0.0, min(1.0, (170 - lum) / 120.0)) if (abs(r-g) < 40) else 0.0
        v = max(orange, dark)
        # Les petits points décoratifs au pied de l'épingle ne font pas partie du logo
        gy = int(H*0.135) + y; gx = int(W*0.25) + x
        if gy > H*0.77 and abs(gx - W/2) > W*0.08: v = 0.0
        ap[x, y] = int(round(255 * v))
bbox = alpha.getbbox()
alpha = alpha.crop(bbox)
out = {}
def png(im):
    b = io.BytesIO(); im.save(b, 'PNG', optimize=True); return b.getvalue()
for scale in (1, 2, 3):
    h = 50 * scale
    w = round(alpha.size[0] * h / alpha.size[1])
    a = alpha.resize((w, h), Image.LANCZOS)
    for name, rgb in (('light', (255, 255, 255)), ('dark', (0x16, 0x21, 0x3a))):
        im = Image.new('RGBA', (w, h), rgb + (0,))
        im.putalpha(a)
        out[f'logo_{name}_{scale}'] = png(im)
icon = Image.open(repo + '/icon-1024.png').convert('RGB')
for scale in (1, 2, 3):
    s = 29 * scale
    out[f'icon_{scale}'] = png(icon.resize((s, s), Image.LANCZOS))
with open(os.path.join(repo, 'web/supabase/functions/wallet/assets.ts'), 'w') as f:
    f.write('/**\n * Images fixes de la carte Apple Wallet, tirées de l\'icône FlashMiam (icon-1024.png) par\n')
    f.write(' * scripts/wallet-assets.py : icône (29 points) et logo monochrome (50 points de haut), clair et foncé.\n */\n')
    f.write('const b64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));\n')
    f.write('export const ASSETS: Record<string, Uint8Array<ArrayBuffer>> = {\n')
    for k, v in out.items():
        f.write(f'  {k}: b64("{base64.b64encode(v).decode()}"),\n')
    f.write('};\n')
print('assets.ts écrit :', ', '.join(f'{k} {len(v)} o' for k, v in out.items()))
