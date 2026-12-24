#!/usr/bin/env python3
"""Turns Lucide SVG icons into compact absolute path strings (M/L/C/Z) for Icons.swift.

usage: gen_icons.py <lucide-static/icons dir> > Sources/Icons.swift
"""
import math, re, sys, xml.etree.ElementTree as ET

ICONS = {  # swift name: lucide file
    'music': 'music', 'shelf': 'inbox', 'stats': 'activity', 'timer': 'timer', 'tools': 'sliders-horizontal',
    'gear': 'settings', 'play': 'play', 'pause': 'pause', 'prev': 'skip-back', 'next': 'skip-forward',
    'paste': 'clipboard-paste', 'trash': 'trash-2', 'x': 'x', 'coffee': 'coffee', 'pipette': 'pipette',
    'snip': 'scissors', 'moon': 'moon', 'mic': 'mic', 'micOff': 'mic-off', 'displayOff': 'monitor-off',
    'power': 'power', 'disk': 'hard-drive', 'battery': 'battery-medium', 'up': 'arrow-up', 'down': 'arrow-down',
    'plus': 'plus', 'reset': 'rotate-ccw', 'layers': 'layers', 'share': 'share-2', 'text': 'scan-text',
    'lock': 'lock', 'check': 'check', 'clock': 'clock', 'file': 'file',
}

def f(v):
    s = f'{v:.2f}'.rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s

def arc(x1, y1, rx, ry, phi, large, sweep, x2, y2):
    if rx == 0 or ry == 0 or (x1 == x2 and y1 == y2):
        return [('L', x2, y2)]
    phi = math.radians(phi); c, s = math.cos(phi), math.sin(phi)
    dx, dy = (x1 - x2) / 2, (y1 - y2) / 2
    xp, yp = c * dx + s * dy, -s * dx + c * dy
    rx, ry = abs(rx), abs(ry)
    lam = xp * xp / rx / rx + yp * yp / ry / ry
    if lam > 1: rx *= math.sqrt(lam); ry *= math.sqrt(lam)
    num = rx*rx*ry*ry - rx*rx*yp*yp - ry*ry*xp*xp
    co = math.sqrt(max(0, num / (rx*rx*yp*yp + ry*ry*xp*xp)))
    if large == sweep: co = -co
    cxp, cyp = co * rx * yp / ry, -co * ry * xp / rx
    cx, cy = c * cxp - s * cyp + (x1 + x2) / 2, s * cxp + c * cyp + (y1 + y2) / 2
    a1 = math.atan2((yp - cyp) / ry, (xp - cxp) / rx)
    a2 = math.atan2((-yp - cyp) / ry, (-xp - cxp) / rx)
    d = a2 - a1
    if sweep and d < 0: d += 2 * math.pi
    if not sweep and d > 0: d -= 2 * math.pi
    n = max(1, math.ceil(abs(d) / (math.pi / 2) - 1e-9)); d /= n
    k = 4 / 3 * math.tan(d / 4); out = []
    def pt(ux, uy): return c * rx * ux - s * ry * uy + cx, s * rx * ux + c * ry * uy + cy
    for i in range(n):
        a, b = a1 + i * d, a1 + (i + 1) * d
        p1 = pt(math.cos(a) - k * math.sin(a), math.sin(a) + k * math.cos(a))
        p2 = pt(math.cos(b) + k * math.sin(b), math.sin(b) - k * math.cos(b))
        out.append(('C', *p1, *p2, *pt(math.cos(b), math.sin(b))))
    return out

def tokens(d):
    # arc flags may be glued to the next number ("0 0119"), so parse them on their own
    i, cmd, need = 0, None, []
    num = re.compile(r'[\s,]*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)'); flag = re.compile(r'[\s,]*([01])')
    count = dict(M=2, L=2, H=1, V=1, C=6, S=4, Q=4, A=7, Z=0)
    while i < len(d):
        m = re.compile(r'[\s,]*([A-Za-z])').match(d, i)
        if m: cmd = m[1]; i = m.end()
        elif not num.match(d, i): break
        a = []
        for j in range(count[cmd.upper()]):
            m = (flag if cmd in 'aA' and j in (3, 4) else num).match(d, i); a.append(float(m[1])); i = m.end()
        yield cmd, a
        if cmd == 'M': cmd = 'L'
        if cmd == 'm': cmd = 'l'

def path(d):
    x = y = sx = sy = 0; lc = None; out = []
    for cmd, a in tokens(d):
        r = cmd.islower(); C = cmd.upper(); ox, oy = (x, y) if r else (0, 0)
        if C == 'Z': out.append(('Z',)); x, y = sx, sy; lc = None; continue
        if C == 'M': x, y = a[0] + ox, a[1] + oy; sx, sy = x, y; out.append(('M', x, y)); lc = None
        elif C == 'L': x, y = a[0] + ox, a[1] + oy; out.append(('L', x, y)); lc = None
        elif C == 'H': x = a[0] + ox; out.append(('L', x, y)); lc = None
        elif C == 'V': y = a[0] + oy; out.append(('L', x, y)); lc = None
        elif C in 'CS':
            if C == 'S': a = [*( (2*x - lc[0] - ox, 2*y - lc[1] - oy) if lc else (x - ox, y - oy)), *a]
            p = [v + (ox if i % 2 == 0 else oy) for i, v in enumerate(a)]
            out.append(('C', *p)); lc = p[2:4]; x, y = p[4:]
        elif C == 'A':
            nx, ny = a[5] + ox, a[6] + oy
            out += arc(x, y, a[0], a[1], a[2], a[3], a[4], nx, ny); x, y = nx, ny; lc = None
        else: raise SystemExit('unsupported ' + cmd)
    return out

def element(e):
    t = e.tag.split('}')[-1]; g = lambda k, d=0: float(e.get(k, d))
    if t == 'path': return path(e.get('d'))
    if t == 'line': return [('M', g('x1'), g('y1')), ('L', g('x2'), g('y2'))]
    if t == 'circle':
        x, y, r = g('cx'), g('cy'), g('r')
        return path(f'M{x+r} {y}A{r} {r} 0 0 1 {x-r} {y}A{r} {r} 0 0 1 {x+r} {y}Z')
    if t in ('polyline', 'polygon'):
        p = [float(v) for v in re.split(r'[\s,]+', e.get('points').strip())]
        return [('M' if i == 0 else 'L', p[i], p[i+1]) for i in range(0, len(p), 2)] + ([('Z',)] if t == 'polygon' else [])
    if t == 'rect':
        x, y, w, h = g('x'), g('y'), g('width'), g('height'); r = g('rx', e.get('ry', 0))
        return path(f'M{x+r} {y}H{x+w-r}A{r} {r} 0 0 1 {x+w} {y+r}V{y+h-r}A{r} {r} 0 0 1 {x+w-r} {y+h}'
                    f'H{x+r}A{r} {r} 0 0 1 {x} {y+h-r}V{y+r}A{r} {r} 0 0 1 {x+r} {y}Z')
    return []

print('// Generated by tools/gen_icons.py from Lucide (ISC License, see LICENSES.md). Do not edit.\n\nenum Icon {')
for name, file in ICONS.items():
    cmds = [c for e in ET.parse(f'{sys.argv[1]}/{file}.svg').getroot() for c in element(e)]
    s = ''.join(c[0] + ' '.join(f(v) for v in c[1:]) for c in cmds)
    print(f'    static let {name}: StaticString = "{s}"')
print('}')
