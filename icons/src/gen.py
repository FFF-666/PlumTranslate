"""Four candidate icons for 梅花转译, as SVG on a 1024 canvas (macOS icon grid: 824 squircle at 100)."""
import math, os

OUT = os.path.dirname(os.path.abspath(__file__))
SQ = 'x="100" y="100" width="824" height="824" rx="185"'


def petals(cx, cy, n_r, p_r, rot=-90):
    pts = []
    for k in range(5):
        a = math.radians(rot + 72 * k)
        pts.append((cx + n_r * math.cos(a), cy + n_r * math.sin(a)))
    return pts


def stamens(cx, cy, r0, r1, n, color, dot, dot_r, width, seed=0):
    s = []
    for i in range(n):
        a = math.radians(i * 360 / n + seed)
        rr = r1 * (0.82 + 0.18 * ((i * 7) % 5) / 4)
        x0, y0 = cx + r0 * math.cos(a), cy + r0 * math.sin(a)
        x1, y1 = cx + rr * math.cos(a), cy + rr * math.sin(a)
        s.append(f'<line x1="{x0:.1f}" y1="{y0:.1f}" x2="{x1:.1f}" y2="{y1:.1f}" stroke="{color}" stroke-width="{width}" stroke-linecap="round"/>')
        s.append(f'<circle cx="{x1:.1f}" cy="{y1:.1f}" r="{dot_r}" fill="{dot}"/>')
    return "".join(s)


def blossom(cx, cy, scale, fill, gap, centre, stamen_c, anther, rot=-90, petal_extra=""):
    n_r, p_r = 118 * scale, 122 * scale
    out = []
    for (x, y) in petals(cx, cy, n_r, p_r, rot):
        out.append(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{p_r:.1f}" fill="{fill}" stroke="{gap}" stroke-width="{10*scale:.1f}" {petal_extra}/>')
    out.append(f'<circle cx="{cx}" cy="{cy}" r="{46*scale:.1f}" fill="{centre}"/>')
    out.append(stamens(cx, cy, 30 * scale, 118 * scale, 16, stamen_c, anther, 9 * scale, 4.5 * scale))
    return "".join(out)


# A — modern: blush background, one big gradient blossom
def icon_a():
    return f'''<defs>
<linearGradient id="a_bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFF7F2"/><stop offset="1" stop-color="#FFE1E7"/></linearGradient>
<radialGradient id="a_p" cx="512" cy="500" r="330" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFD3DE"/><stop offset="0.45" stop-color="#FF7B9C"/><stop offset="1" stop-color="#D62F5F"/></radialGradient>
</defs>
<rect {SQ} fill="url(#a_bg)"/>
<path d="M190 860 C 300 760, 360 700, 430 610" stroke="#5B3A2E" stroke-width="34" fill="none" stroke-linecap="round"/>
<path d="M300 770 C 250 720, 230 680, 225 630" stroke="#5B3A2E" stroke-width="18" fill="none" stroke-linecap="round"/>
<circle cx="222" cy="612" r="30" fill="#E8476F"/>
{blossom(530, 470, 1.32, "url(#a_p)", "#FFEFF2", "#A3173F", "#B8284F", "#FFC93C")}'''


# B — ink painting: rice paper, ink branch, red plum, seal with 译
def icon_b(seal=True):
    flowers = [(600, 400, 0.78, -80), (390, 610, 0.55, -100), (720, 640, 0.42, -60)]
    fl = "".join(blossom(x, y, s, "#E0314F", "#F4EAD5", "#F7C64B", "#8E1A2C", "#F7C64B", r) for x, y, s, r in flowers)
    return f'''<defs>
<linearGradient id="b_bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#FAF4E6"/><stop offset="1" stop-color="#EFE3C8"/></linearGradient>
</defs>
<rect {SQ} fill="url(#b_bg)"/>
<path d="M160 830 C 300 760, 330 690, 400 615 S 520 470, 600 410 S 760 250, 860 200" stroke="#2B2320" stroke-width="30" fill="none" stroke-linecap="round"/>
<path d="M470 520 C 560 560, 660 600, 720 640" stroke="#2B2320" stroke-width="16" fill="none" stroke-linecap="round"/>
<path d="M720 300 C 760 340, 790 360, 830 370" stroke="#2B2320" stroke-width="10" fill="none" stroke-linecap="round"/>
<circle cx="835" cy="368" r="20" fill="#C9213F"/><circle cx="865" cy="198" r="17" fill="#C9213F"/><circle cx="300" cy="752" r="16" fill="#C9213F"/>
{fl}
''' + ('''<rect x="236" y="196" width="150" height="150" rx="14" fill="#C62B32"/>
<text x="311" y="306" font-family="Songti SC, STSong, serif" font-weight="900" font-size="112" fill="#FAF4E6" text-anchor="middle">译</text>''' if seal else "")


# C — refined pixel art: night indigo background, pixel blossom sampled on a 24 grid
def icon_c():
    N, cell, ox, oy = 24, 26, 512 - 12 * 26, 488 - 12 * 26
    cx, cy = 12.0, 12.0
    P = petals(cx, cy, 5.6, 5.0)
    def owner(x, y):
        px, py = x + 0.5, y + 0.5
        if math.hypot(px - cx, py - cy) <= 2.0:
            return "c"
        best = None
        for k, (qx, qy) in enumerate(P):
            d = math.hypot(px - qx, py - qy)
            if d <= 5.0 and (best is None or d < best[0]):
                best = (d, k)
        return best[1] if best else None
    grid = {(x, y): owner(x, y) for y in range(N) for x in range(N)}
    rects = []
    for (x, y), o in grid.items():
        if o is None:
            continue
        if o == "c":
            r = math.hypot(x + 0.5 - cx, y + 0.5 - cy)
            col = "#FFD166" if r < 1.2 else "#B8164A"
        else:
            nb = [grid.get((x + dx, y + dy)) for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1))]
            edge = any(n is None for n in nb)
            seam = any(n not in (None, "c", o) for n in nb) and o < max(n for n in nb if isinstance(n, int))
            r = math.hypot(x + 0.5 - cx, y + 0.5 - cy)
            if edge:
                col = "#7A1E48"
            elif seam:
                col = "#C2306A"
            else:
                col = "#FFC2D1" if r < 4.2 else ("#FF8FAB" if r < 7.2 else "#E8487A")
        rects.append(f'<rect x="{ox + x*cell}" y="{oy + y*cell}" width="{cell}" height="{cell}" fill="{col}"/>')
    # anthers: pixel dots between petals
    for k in range(5):
        a = math.radians(-90 + 36 + 72 * k)
        x, y = round(cx - 0.5 + 3.0 * math.cos(a)), round(cy - 0.5 + 3.0 * math.sin(a))
        rects.append(f'<rect x="{ox + x*cell}" y="{oy + y*cell}" width="{cell}" height="{cell}" fill="#FFD166"/>')
    stars = [(250, 250, 18), (790, 230, 14), (820, 760, 18), (230, 780, 12), (700, 160, 10)]
    st = "".join(f'<rect x="{x}" y="{y}" width="{s}" height="{s}" fill="#F6E7B0" opacity="0.85"/>' for x, y, s in stars)
    return f'''<defs><linearGradient id="c_bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#2A2F5E"/><stop offset="1" stop-color="#151833"/></linearGradient></defs>
<rect {SQ} fill="url(#c_bg)"/>{st}{"".join(rects)}'''


# D — speech bubble: plum gradient, white bubble holding a blossom, sound waves
def icon_d():
    return f'''<defs><linearGradient id="d_bg" x1="0" y1="0" x2="0.4" y2="1"><stop offset="0" stop-color="#FF7E9D"/><stop offset="1" stop-color="#C0174E"/></linearGradient>
<radialGradient id="d_p" cx="470" cy="452" r="160" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFC1CF"/><stop offset="1" stop-color="#E23B68"/></radialGradient></defs>
<rect {SQ} fill="url(#d_bg)"/>
<path d="M260 300 Q260 230 330 230 L610 230 Q680 230 680 300 L680 600 Q680 670 610 670 L420 670 L320 770 L340 670 L330 670 Q260 670 260 600 Z" fill="#FFFFFF"/>
{blossom(470, 452, 0.66, "url(#d_p)", "#FFFFFF", "#A3173F", "#B8284F", "#FFC93C")}
<path d="M735 380 Q775 450 735 520" stroke="#FFFFFF" stroke-width="30" fill="none" stroke-linecap="round" opacity="0.95"/>
<path d="M800 330 Q870 450 800 570" stroke="#FFFFFF" stroke-width="30" fill="none" stroke-linecap="round" opacity="0.7"/>'''


ICONS = {"A": icon_a, "B": icon_b, "C": icon_c, "D": icon_d}
NAMES = {"A": "A · 现代渐变", "B": "B · 水墨国风", "C": "C · 像素精修", "D": "D · 语音气泡"}


def svg(body, w=1024, h=1024, vb="0 0 1024 1024"):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="{vb}">{body}</svg>'


def uniq(body, k):
    """Prefix gradient ids so several icons can share one sheet."""
    for gid in ("a_bg", "a_p", "b_bg", "c_bg", "d_bg", "d_p"):
        body = body.replace(f'id="{gid}"', f'id="{k}{gid}"').replace(f'url(#{gid})', f'url(#{k}{gid})')
    return body


if __name__ == "__main__":
    for k, f in ICONS.items():
        open(os.path.join(OUT, f"icon_{k}.svg"), "w").write(svg(f()))
    open(os.path.join(OUT, "icon_B_noseal.svg"), "w").write(svg(icon_b(seal=False)))
    W = H = 1600
    parts = ['<rect width="1600" height="1600" fill="#F3F2EF"/>']
    for i, k in enumerate("ABCD"):
        x0, y0 = 40 + (i % 2) * 790, 30 + (i // 2) * 790
        parts.append(f'<g transform="translate({x0},{y0}) scale(0.5)">{uniq(ICONS[k](), f"s{k}")}</g>')
        parts.append(f'<rect x="{x0+530}" y="{y0+60}" width="200" height="420" rx="24" fill="#26262B"/>')
        for j, (sz, yy) in enumerate(((128, 80), (64, 240), (32, 340))):
            xx = x0 + 630 - sz / 2
            parts.append(f'<g transform="translate({xx},{y0+yy}) scale({sz/1024})">{uniq(ICONS[k](), f"d{k}{j}")}</g>')
        parts.append(f'<text x="{x0+630}" y="{y0+450}" font-family="PingFang SC" font-size="22" fill="#BBB" text-anchor="middle">Dock 大小</text>')
        parts.append(f'<text x="{x0+256}" y="{y0+560}" font-family="PingFang SC" font-size="40" font-weight="600" fill="#222" text-anchor="middle">{NAMES[k]}</text>')
    open(os.path.join(OUT, "sheet.svg"), "w").write(svg("".join(parts), W, H, f"0 0 {W} {H}"))
