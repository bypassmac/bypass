#!/usr/bin/env python3
# werkzeug_sprites3d.py – 3D-Pixel-Sprites für die Einrichtung (1.12.): Remote Play (räumliches WLAN-Zeichen) und
# Recordings (dicker Aufnahmeknopf). Gleicher Stil wie bypass-capture-/controller-/logo-sheet: 24 Bilder à 320 × 320,
# Objekt dreht sich langsam hin und her, Licht von links oben, Bayer-4×4-Raster, weiße Punkte auf transparent.
# Aufruf: python3 werkzeug_sprites3d.py  → bypass-remote-sheet.png, bypass-rec-sheet.png in grafik/
import math, os
import numpy as np
from PIL import Image

N, S = 24, 320
BAYER = np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]], dtype=np.float32)

def norm(v): return v / np.linalg.norm(v, axis=-1, keepdims=True).clip(1e-9)

def sd_box(p, b):
    q = np.abs(p) - b
    return np.linalg.norm(np.maximum(q, 0), axis=-1) + np.minimum(np.max(q, axis=-1), 0)

def sd_rundbox(p, b, r): return sd_box(p, b - r) - r

def sd_zyl_z(p, r, h, rund=0.0):
    # Zylinder entlang z (Achse zur Kamera), Radius r, halbe Tiefe h, Kanten gerundet
    d = np.stack([np.linalg.norm(p[..., :2], axis=-1) - (r - rund), np.abs(p[..., 2]) - (h - rund)], -1)
    return np.minimum(np.max(d, -1), 0) + np.linalg.norm(np.maximum(d, 0), axis=-1) - rund

def sd_bogen(p, R, dicke, tiefe, halbwinkel):
    # Kreisbogen um den Punkt (0,0) in der xy-Ebene, nach oben geöffnet (Mitte bei +y), extrudiert in z
    w = np.arctan2(p[..., 0], p[..., 1])               # 0 = senkrecht nach oben
    r = np.linalg.norm(p[..., :2], axis=-1)
    # Abstand im Querschnitt (radial, z) – mit abgerundetem Ende über den Winkel
    innen = np.abs(w) <= halbwinkel
    q = np.stack([r - R, p[..., 2]], -1)
    d_quer = np.linalg.norm(np.maximum(np.abs(q) - np.array([dicke, tiefe]), 0), axis=-1) + np.minimum(np.max(np.abs(q) - np.array([dicke, tiefe]), -1), 0)
    # Endkappe: Abstand zum Bogenende (Kugelkappe)
    ende = np.stack([R * np.sin(np.sign(w) * halbwinkel), R * np.cos(halbwinkel) * np.ones_like(w), np.zeros_like(w)], -1)
    d_ende = np.linalg.norm(p - ende, axis=-1) - min(dicke, tiefe)
    return np.where(innen, d_quer - 3, d_ende)

def drehe_y(p, a):
    c, s = math.cos(a), math.sin(a)
    x, y, z = p[..., 0], p[..., 1], p[..., 2]
    return np.stack([c * x + s * z, y, -s * x + c * z], -1)

def drehe_x(p, a):
    c, s = math.cos(a), math.sin(a)
    x, y, z = p[..., 0], p[..., 1], p[..., 2]
    return np.stack([x, c * y - s * z, s * y + c * z], -1)

def sd_rohrbogen(p, R, r, halbwinkel):
    # Bogen als rundes Rohr (Radius r) um (0,0) in der xy-Ebene, Mitte oben – Enden automatisch rund (1.12. neu)
    w = np.clip(np.arctan2(p[..., 0], p[..., 1]), -halbwinkel, halbwinkel)
    q = np.stack([R * np.sin(w), R * np.cos(w), np.zeros_like(w)], -1)
    return np.linalg.norm(p - q, axis=-1) - r

def szene_remote(p):
    # WLAN-Zeichen: kleiner runder Punkt unten, drei schlanke Rohr-Bögen mit klaren Lücken
    q = p - np.array([0, -96, 0])
    d = np.linalg.norm(q, axis=-1) - 21
    for R in (62.0, 112.0, 162.0):
        d = np.minimum(d, sd_rohrbogen(q, R, 15.0, 0.78))
    return d

def szene_rec(p):
    # Recordings (1.12. neu): 3D-Videokamera wie das bekannte Kamera-Symbol – abgerundeter Körper, rechts das
    # trapezförmige Objektivteil, vorne ein erhabener Aufnahmepunkt
    k = p - np.array([-34.0, 0, 0])
    koerper = sd_rundbox(k, np.array([78.0, 56.0, 34.0]), 14.0)
    # Trapez: schmal am Körper, breiter nach rechts (Prisma, z-Tiefe wie der Körper, Kanten leicht gerundet)
    x, y = p[..., 0], p[..., 1]
    breite = 22.0 + (x - 44.0) * 0.5
    d_y = np.abs(y) - breite
    d_x = np.maximum(44.0 - x, x - 112.0)
    d_z = np.abs(p[..., 2]) - 28.0
    trapez = np.maximum(np.maximum(d_x, d_y * 0.85), d_z) - 7.0
    punkt = sd_zyl_z(p - np.array([-34.0, 0, -38.0]), 22.0, 8.0, 4.0)
    return np.minimum(np.minimum(koerper, trapez), punkt)

def rendere(szene, a_y, a_x):
    ys, xs = np.mgrid[0:S, 0:S].astype(np.float32)
    # orthografische Kamera, Blick in +z; Objekt dreht sich
    o = np.stack([xs - S / 2 + 0.5, -(ys - S / 2 + 0.5), np.full_like(xs, -400.0)], -1)
    rd = np.array([0, 0, 1.0], dtype=np.float32)
    t = np.zeros(xs.shape, np.float32); treffer = np.zeros(xs.shape, bool)
    def sdf(pw):
        return szene(drehe_x(drehe_y(pw, a_y), a_x))
    for _ in range(110):
        p = o + rd * t[..., None]
        d = sdf(p)
        treffer |= d < 0.4
        t = np.where(treffer, t, t + np.maximum(d, 0.5))
        if (t > 900).all(): break
    p = o + rd * t[..., None]
    e = 0.8
    n = norm(np.stack([sdf(p + [e, 0, 0]) - sdf(p - [e, 0, 0]), sdf(p + [0, e, 0]) - sdf(p - [0, e, 0]), sdf(p + [0, 0, e]) - sdf(p - [0, 0, e])], -1))
    licht = norm(np.array([-0.55, 0.65, -0.55]))
    diff = np.clip((n * licht).sum(-1), 0, 1)
    rand = np.clip(1 - np.abs(n[..., 2]), 0, 1) ** 2          # helle Kanten wie bei den anderen Sprites
    ton = np.clip(0.04 + 0.72 * diff + 0.22 * rand, 0, 1)
    schwelle = (BAYER[(ys.astype(int) % 4), (xs.astype(int) % 4)] + 0.5) / 16
    an = treffer & (ton > schwelle) & (t < 900)
    bild = np.zeros((S, S, 4), np.uint8)
    bild[an] = (255, 255, 255, 255)
    return bild

def sheet(szene, name, kipp=-0.32):
    streifen = np.zeros((S, S * N, 4), np.uint8)
    for i in range(N):
        a = math.sin(i / N * 2 * math.pi) * 0.55       # langsames Hin- und Herdrehen (±31°), nahtlose Schleife
        streifen[:, i * S:(i + 1) * S] = rendere(szene, a, kipp)
    pfad = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'grafik', name + '.png')
    Image.fromarray(streifen, 'RGBA').save(pfad, optimize=True)
    print('geschrieben', pfad)

if __name__ == '__main__':
    sheet(szene_remote, 'bypass-remote-sheet', kipp=-0.12)
    sheet(szene_rec, 'bypass-rec-sheet', kipp=-0.22)
