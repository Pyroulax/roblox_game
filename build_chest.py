# -*- coding: utf-8 -*-
"""
Coffre au trésor low-poly pour Roblox — génération complète via Blender (bpy).

Usage :
    blender --background --factory-startup --python build_chest.py

Produit dans ./output :
    Chest_LowPoly.blend, Chest_Static.fbx, Chest_Animated.fbx, Chest_Animated_Close.fbx,
    Chest_Color.png, Chest_Metalness.png, Chest_Roughness.png, Chest_Normal.png,
    Preview_Closed.png, Preview_Open.png, build_report.json

Conventions : Z = haut, avant du coffre = -Y, charnière = +Y. 1 unité Blender = 1 stud
(unité de scène réglée à 0,01 m => le FBX est écrit en centimètres, 1 cm = 1 unité).
"""
import bpy
import bmesh
import math
import json
import os
import struct
import zlib
import numpy as np
from mathutils import Vector, Matrix

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "output")
os.makedirs(OUT, exist_ok=True)

TEX = 1024
FPS = 30

# --------------------------------------------------------------------------------------
# Dimensions (unités Blender = studs)
# --------------------------------------------------------------------------------------
HX, HY = 2.5, 1.5          # demi-largeur (X) / demi-profondeur (Y) du bois
BODY_H = 1.9               # hauteur du corps (jonction couvercle)
WALL = 0.16                # épaisseur des parois
FLOOR = 0.2                # épaisseur du fond
LID_WALL = 0.35            # partie droite du couvercle avant le bombé
LID_RZ = 0.75              # hauteur du bombé
ARC_SEGS = 6               # facettes du bombé
BEVEL = 0.035
HINGE = Vector((0.0, 1.58, BODY_H))   # axe de charnière (parallèle à X)

# protrusions étagées des ferrures (évite le z-fighting)
P_RING, P_STRAP, P_CORNER = 0.045, 0.055, 0.065

# tags de "matériau" -> zone de l'atlas
WOOD, DARK, GOLD, IRON = 0, 1, 2, 3
M = 8.0 / TEX  # marge UV
REGIONS = {
    WOOD: (0.0, 0.5, 1.0, 1.0),
    DARK: (0.0, 0.0, 0.5, 0.5),
    GOLD: (0.5, 0.25, 1.0, 0.5),
    IRON: (0.5, 0.0, 0.75, 0.25),
}
BOUND_LO = Vector((-2.7, -1.8, -0.1))
BOUND_HI = Vector((2.7, 1.8, 3.2))


# ======================================================================================
# 1. TEXTURES (générées dans l'espace UV, numpy, écrites en PNG)
# ======================================================================================
def write_png(path, arr):
    """arr: float [H, W, 3] dans [0,1], ligne 0 = bas de l'image (convention UV)."""
    a = np.clip(arr * 255.0 + 0.5, 0, 255).astype(np.uint8)[::-1]
    h, w, c = a.shape
    ctype = {1: 0, 3: 2, 4: 6}[c]
    raw = b"".join(b"\x00" + a[y].tobytes() for y in range(h))

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    data = (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, ctype, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9))
            + chunk(b"IEND", b""))
    with open(path, "wb") as f:
        f.write(data)


def vnoise(h, w, gy, gx, seed):
    r = np.random.default_rng(seed).random((int(gy) + 2, int(gx) + 2))
    ys = (np.arange(h) + 0.5) / h * gy
    xs = (np.arange(w) + 0.5) / w * gx
    y0 = np.floor(ys).astype(int)
    x0 = np.floor(xs).astype(int)
    fy = ys - y0
    fx = xs - x0
    fy = (fy * fy * (3 - 2 * fy))[:, None]
    fx = (fx * fx * (3 - 2 * fx))[None, :]
    a = r[y0][:, x0]
    b = r[y0][:, x0 + 1]
    c = r[y0 + 1][:, x0]
    d = r[y0 + 1][:, x0 + 1]
    return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy


def fbm(h, w, gy, gx, seed, octaves=4):
    acc = np.zeros((h, w))
    amp, tot = 1.0, 0.0
    for i in range(octaves):
        acc += amp * vnoise(h, w, gy * 2 ** i, gx * 2 ** i, seed + 17 * i)
        tot += amp
        amp *= 0.5
    return acc / tot


def wood_region(h, w, n_planks, seed, light, dark, seam_col):
    rng = np.random.default_rng(seed)
    t = np.repeat(((np.arange(h) + 0.5) / h)[:, None], w, axis=1)
    s = np.repeat(((np.arange(w) + 0.5) / w)[None, :], h, axis=0)
    tp = t * n_planks
    p = np.floor(tp).astype(int)
    q = tp - p
    seg_len = 0.42
    joint_off = rng.random(n_planks + 1)
    sj = (s + joint_off[p]) / seg_len
    seg = np.floor(sj).astype(int)
    sq = sj - seg
    tints = rng.random(n_planks * 100 + 100)
    phase = rng.random(n_planks * 100 + 100)
    sid = p * 100 + seg
    warp = fbm(h, w, 10, 3, seed + 1, 3)
    rings = np.sin((q * 2.6 + warp * 2.2 + phase[sid]) * 2 * np.pi * 1.7) * 0.5 + 0.5
    streak = fbm(h, w, n_planks * 36, 5, seed + 2, 3)
    g = 0.5 * rings + 0.5 * streak
    g = np.clip(g * 0.85 + (tints[sid] - 0.5) * 0.45 + 0.07, 0, 1)
    light, dark, seam_col = (np.array(light), np.array(dark), np.array(seam_col))
    col = dark[None, None] + (light - dark)[None, None] * g[..., None]
    dq = np.minimum(q, 1 - q) * (h / n_planks)          # px jusqu'au joint de planche
    ds = np.minimum(sq, 1 - sq) * seg_len * w           # px jusqu'au joint bout-à-bout
    d = np.minimum(dq, ds)
    groove = np.clip(1.0 - (d - 0.5) / 2.5, 0, 1)
    ao = 0.72 + 0.28 * np.clip(d / 16.0, 0, 1)
    col = col * ao[..., None]
    col = col * (1 - groove[..., None]) + seam_col[None, None] * groove[..., None]
    height = 0.55 + 0.10 * (g - 0.5) - 0.45 * groove
    rough = np.clip(0.80 + 0.10 * (streak - 0.5) + 0.12 * groove, 0, 1)
    metal = np.zeros((h, w))
    return col, metal, rough, height


def gold_region(h, w, seed):
    n1 = fbm(h, w, 6, 6, seed, 4)
    n2 = fbm(h, w, 40, 40, seed + 5, 3)
    base = np.array((0.97, 0.76, 0.33))
    deep = np.array((0.74, 0.50, 0.17))
    k = np.clip(0.35 + 0.9 * (n1 - 0.5) + 0.25 * (n2 - 0.5), 0, 1)
    col = deep[None, None] + (base - deep)[None, None] * (1 - k * 0.6)[..., None]
    rough = np.clip(0.30 + 0.07 * (n2 - 0.5) + 0.06 * (n1 - 0.5), 0.22, 0.38)
    metal = np.ones((h, w))
    height = 0.5 + 0.25 * (n2 - 0.5)
    return col, metal, rough, height


def iron_region(h, w, seed):
    n = fbm(h, w, 12, 12, seed, 3)
    col = np.zeros((h, w, 3)) + np.array((0.05, 0.045, 0.045))[None, None] * (0.8 + 0.4 * n)[..., None]
    return col, np.zeros((h, w)), 0.65 + 0.1 * (n - 0.5), 0.5 + 0.1 * (n - 0.5)


def build_textures():
    color = np.zeros((TEX, TEX, 3))
    metal = np.zeros((TEX, TEX))
    rough = np.zeros((TEX, TEX))
    height = np.zeros((TEX, TEX))

    def fill(rect, res):
        u0, v0, u1, v1 = rect
        r0, r1 = int(v0 * TEX), int(v1 * TEX)
        c0, c1 = int(u0 * TEX), int(u1 * TEX)
        c, m, r, hgt = res
        color[r0:r1, c0:c1] = c
        metal[r0:r1, c0:c1] = m
        rough[r0:r1, c0:c1] = r
        height[r0:r1, c0:c1] = hgt

    def dims(rect):
        u0, v0, u1, v1 = rect
        return int((v1 - v0) * TEX), int((u1 - u0) * TEX)

    # zone inutilisée -> or (sécurité)
    fill((0.75, 0.0, 1.0, 0.25), gold_region(*dims((0.75, 0.0, 1.0, 0.25)), 99))
    fill(REGIONS[WOOD], wood_region(*dims(REGIONS[WOOD]), 7, 11,
                                    light=(0.66, 0.40, 0.20), dark=(0.40, 0.21, 0.09),
                                    seam_col=(0.14, 0.07, 0.03)))
    fill(REGIONS[DARK], wood_region(*dims(REGIONS[DARK]), 7, 23,
                                    light=(0.25, 0.14, 0.075), dark=(0.13, 0.07, 0.035),
                                    seam_col=(0.04, 0.02, 0.01)))
    fill(REGIONS[GOLD], gold_region(*dims(REGIONS[GOLD]), 5))
    fill(REGIONS[IRON], iron_region(*dims(REGIONS[IRON]), 3))

    # carte de normales (OpenGL, +Y) à partir de la hauteur
    hb = height.copy()
    for _ in range(2):
        hb = (hb + np.roll(hb, 1, 0) + np.roll(hb, -1, 0) + np.roll(hb, 1, 1) + np.roll(hb, -1, 1)) / 5.0
    strength = 3.0
    dx = (np.roll(hb, -1, 1) - np.roll(hb, 1, 1)) * 0.5
    dy = (np.roll(hb, -1, 0) - np.roll(hb, 1, 0)) * 0.5
    n = np.stack((-dx * strength, -dy * strength, np.ones_like(hb)), axis=-1)
    n /= np.linalg.norm(n, axis=-1, keepdims=True)
    normal = n * 0.5 + 0.5

    gray = lambda a: np.repeat(a[..., None], 3, axis=2)
    paths = {
        "Color": os.path.join(OUT, "Chest_Color.png"),
        "Metalness": os.path.join(OUT, "Chest_Metalness.png"),
        "Roughness": os.path.join(OUT, "Chest_Roughness.png"),
        "Normal": os.path.join(OUT, "Chest_Normal.png"),
    }
    write_png(paths["Color"], color)
    write_png(paths["Metalness"], gray(metal))
    write_png(paths["Roughness"], gray(rough))
    write_png(paths["Normal"], normal)
    return paths


# ======================================================================================
# 2. GÉOMÉTRIE
# ======================================================================================
class Part:
    """Accumule des pièces (sommets + faces taguées) pour former un mesh."""

    def __init__(self):
        self.verts = []
        self.faces = []  # (indices, tag)

    def add_bm(self, bm, tag=None):
        bm.normal_update()
        off = len(self.verts)
        bm.verts.index_update()
        for v in bm.verts:
            self.verts.append(v.co.copy())
        for f in bm.faces:
            self.faces.append(([off + v.index for v in f.verts], f.material_index if tag is None else tag))
        bm.free()


def bm_box(x0, x1, y0, y1, z0, z1, tag, bevel=0.0):
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1.0)
    c = Vector(((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2))
    s = Vector((x1 - x0, y1 - y0, z1 - z0))
    for v in bm.verts:
        v.co = Vector((c.x + v.co.x * s.x, c.y + v.co.y * s.y, c.z + v.co.z * s.z))
    if bevel > 0:
        bmesh.ops.bevel(bm, geom=list(bm.edges), offset=bevel, offset_type='OFFSET',
                        segments=1, profile=0.5, affect='EDGES', clamp_overlap=True)
    for f in bm.faces:
        f.material_index = tag
    return bm


def bm_cyl(center, axis, radius, radius2, depth, segs, tag, base_on_center=False):
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, cap_tris=False, segments=segs,
                          radius1=radius, radius2=radius2, depth=depth)
    if base_on_center:
        bmesh.ops.translate(bm, verts=bm.verts, vec=(0, 0, depth / 2))
    rot = Vector((0, 0, 1)).rotation_difference(Vector(axis).normalized()).to_matrix().to_4x4()
    bmesh.ops.transform(bm, matrix=Matrix.Translation(Vector(center)) @ rot, verts=bm.verts)
    for f in bm.faces:
        f.material_index = tag
    return bm


def bm_prism_x(poly, x0, x1, tag):
    """Prisme : polygone fermé dans le plan YZ, extrudé de x0 à x1."""
    bm = bmesh.new()
    a = [bm.verts.new((x0, y, z)) for (y, z) in poly]
    b = [bm.verts.new((x1, y, z)) for (y, z) in poly]
    n = len(poly)
    for i in range(n):
        j = (i + 1) % n
        bm.faces.new((a[i], a[j], b[j], b[i]))
    bm.faces.new(a)
    bm.faces.new(list(reversed(b)))
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    for f in bm.faces:
        f.material_index = tag
    return bm


def offset_polyline(pts, d):
    """Décalage (miter) d'une polyligne ouverte YZ ; normale extérieure = (-dz, dy)."""
    P = [Vector(p) for p in pts]
    segn = []
    for i in range(len(P) - 1):
        dvec = (P[i + 1] - P[i]).normalized()
        segn.append(Vector((-dvec.y, dvec.x)))
    out = []
    for i, p in enumerate(P):
        if i == 0:
            n = segn[0]
            out.append(p + n * d)
        elif i == len(P) - 1:
            n = segn[-1]
            out.append(p + n * d)
        else:
            m = (segn[i - 1] + segn[i]).normalized()
            out.append(p + m * (d / max(m.dot(segn[i]), 0.3)))
    return out, segn


def bm_profile_band(profile, d_out, d_in, x0, x1, tag):
    """Bande (ferrure) qui suit le profil du couvercle."""
    O, _ = offset_polyline(profile, d_out)
    I, _ = offset_polyline(profile, -d_in)
    bm = bmesh.new()
    o0 = [bm.verts.new((x0, p.x, p.y)) for p in O]
    o1 = [bm.verts.new((x1, p.x, p.y)) for p in O]
    i0 = [bm.verts.new((x0, p.x, p.y)) for p in I]
    i1 = [bm.verts.new((x1, p.x, p.y)) for p in I]
    n = len(O)
    for j in range(n - 1):
        bm.faces.new((o0[j], o0[j + 1], o1[j + 1], o1[j]))
        bm.faces.new((i0[j], i1[j], i1[j + 1], i0[j + 1]))
        bm.faces.new((o0[j], i0[j], i0[j + 1], o0[j + 1]))
        bm.faces.new((o1[j], o1[j + 1], i1[j + 1], i1[j]))
    for j in (0, n - 1):
        bm.faces.new((o0[j], o1[j], i1[j], i0[j]))
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    for f in bm.faces:
        f.material_index = tag
    return bm


def lid_profile():
    pts = [(-HY, BODY_H)]
    for k in range(ARC_SEGS + 1):
        a = math.pi * k / ARC_SEGS
        pts.append((-HY * math.cos(a), BODY_H + LID_WALL + LID_RZ * math.sin(a)))
    pts.append((HY, BODY_H))
    return pts


def rivet(part, pos, normal):
    part.add_bm(bm_cyl(pos, normal, 0.055, 0.032, 0.04, 6, GOLD, base_on_center=True))


def build_base():
    part = Part()
    # --- corps creux en bois ---
    bm = bm_box(-HX, HX, -HY, HY, 0.0, BODY_H, WOOD, bevel=BEVEL)
    bm.normal_update()
    top = max((f for f in bm.faces if f.normal.z > 0.9), key=lambda f: f.calc_center_median().z)
    bmesh.ops.inset_region(bm, faces=[top], thickness=WALL, depth=0.0, use_even_offset=True)
    xi = max(abs(v.co.x) for v in top.verts) + 1e-3
    yi = max(abs(v.co.y) for v in top.verts) + 1e-3
    res = bmesh.ops.extrude_face_region(bm, geom=[top])
    new_verts = [g for g in res["geom"] if isinstance(g, bmesh.types.BMVert)]
    bmesh.ops.translate(bm, verts=new_verts, vec=(0, 0, -(BODY_H - FLOOR)))
    if top.is_valid:  # la face d'origine reste en place : on l'enlève pour ouvrir la cavité
        bmesh.ops.delete(bm, geom=[top], context='FACES_ONLY')
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.normal_update()
    for f in bm.faces:
        c = f.calc_center_median()
        if abs(c.x) <= xi and abs(c.y) <= yi and FLOOR - 1e-3 <= c.z < BODY_H - 1e-3:
            f.material_index = DARK
    part.add_bm(bm)

    # --- cerclages (bas et haut) ---
    # Hauteurs étagées de quelques millièmes : aucune face de ferrure n'est coplanaire
    # avec le bois ou une autre ferrure (sinon z-fighting dans Roblox / artefacts noirs).
    for (z0, z1) in ((0.004, 0.2), (BODY_H - 0.18, BODY_H - 0.012)):
        o = P_RING
        part.add_bm(bm_box(-HX - o, HX + o, -HY - o, -HY + 0.06, z0, z1, GOLD))
        part.add_bm(bm_box(-HX - o, HX + o, HY - 0.06, HY + o, z0, z1, GOLD))
        part.add_bm(bm_box(-HX - o, -HX + 0.06, -HY + 0.06, HY - 0.06, z0, z1, GOLD))
        part.add_bm(bm_box(HX - 0.06, HX + o, -HY + 0.06, HY - 0.06, z0, z1, GOLD))
    # --- sangles verticales avant/arrière ---
    for sx in (-1.4, 1.4):
        o = P_STRAP
        part.add_bm(bm_box(sx - 0.12, sx + 0.12, -HY - o, -HY + 0.05, 0.008, BODY_H - 0.007, GOLD))
        part.add_bm(bm_box(sx - 0.12, sx + 0.12, HY - 0.05, HY + o, 0.008, BODY_H - 0.007, GOLD))
        for z in (0.48, 0.95, 1.42):
            rivet(part, (sx, -HY - o, z), (0, -1, 0))
            rivet(part, (sx, HY + o, z), (0, 1, 0))
    # --- coins ---
    o = P_CORNER
    for sx in (-1, 1):
        for sy in (-1, 1):
            xa, xb = sorted((sx * (HX - 0.14), sx * (HX + o)))
            ya, yb = sorted((sy * (HY - 0.14), sy * (HY + o)))
            part.add_bm(bm_box(xa, xb, ya, yb, 0.012, BODY_H - 0.003, GOLD))
            for z in (0.5, 1.4):
                rivet(part, (sx * (HX - 0.05), sy * (HY + o), z), (0, sy, 0))
                rivet(part, (sx * (HX + o), sy * (HY - 0.05), z), (sx, 0, 0))
    # --- serrure (partie fixe) ---
    part.add_bm(bm_box(-0.38, 0.38, -HY - 0.08, -HY + 0.03, 1.08, BODY_H - 0.04, GOLD, bevel=0.015))
    for (x, z) in ((-0.29, 1.17), (0.29, 1.17), (-0.29, 1.77), (0.29, 1.77)):
        rivet(part, (x, -HY - 0.08, z), (0, -1, 0))
    part.add_bm(bm_cyl((0, -HY - 0.08, 1.36), (0, -1, 0), 0.055, 0.055, 0.016, 8, IRON, base_on_center=True))
    part.add_bm(bm_box(-0.024, 0.024, -HY - 0.096, -HY - 0.07, 1.22, 1.36, IRON))
    # --- charnières (partie fixe : platine + fût) ---
    for hx in (-1.9, 1.9):
        part.add_bm(bm_box(hx - 0.15, hx + 0.15, HY - 0.02, HINGE.y, 1.5, BODY_H - 0.05, GOLD))
        part.add_bm(bm_cyl((hx, HINGE.y, HINGE.z), (1, 0, 0), 0.06, 0.06, 0.34, 8, GOLD))
    return part


def build_lid():
    part = Part()
    prof = lid_profile()
    bm = bm_prism_x(prof, -HX, HX, WOOD)
    bmesh.ops.bevel(bm, geom=list(bm.edges), offset=0.03, offset_type='OFFSET',
                    segments=1, profile=0.5, affect='EDGES', clamp_overlap=True)
    bm.normal_update()
    for f in bm.faces:
        f.material_index = DARK if f.normal.z < -0.99 else WOOD
    part.add_bm(bm)

    # polyligne ouverte avant -> arrière par le dessus ; extrémités relevées de 6 mm
    # pour ne pas être coplanaires avec le dessous du couvercle
    open_prof = list(prof)
    open_prof[0] = (prof[0][0], BODY_H + 0.006)
    open_prof[-1] = (prof[-1][0], BODY_H + 0.006)
    # bandes d'extrémité (prolongent les coins)
    for sx in (-1, 1):
        xa, xb = sorted((sx * (HX - 0.14), sx * (HX + P_CORNER)))
        part.add_bm(bm_profile_band(open_prof, P_CORNER, 0.03, xa, xb, GOLD))
    # sangles (prolongent les sangles du corps) + rivets
    O, segn = offset_polyline(open_prof, P_STRAP)
    for sx in (-1.4, 1.4):
        part.add_bm(bm_profile_band(open_prof, P_STRAP, 0.03, sx - 0.12, sx + 0.12, GOLD))
        for j in (0, 2, 5):
            mid = (O[j] + O[j + 1]) / 2
            nrm = segn[j]
            rivet(part, (sx, mid.x, mid.y), (0, nrm.x, nrm.y))
    # cerclage bas du couvercle
    z0, z1, o = BODY_H + 0.012, BODY_H + 0.16, P_RING
    part.add_bm(bm_box(-HX - o, HX + o, -HY - o, -HY + 0.06, z0, z1, GOLD))
    part.add_bm(bm_box(-HX - o, HX + o, HY - 0.06, HY + o, z0, z1, GOLD))
    part.add_bm(bm_box(-HX - o, -HX + 0.06, -HY + 0.06, HY - 0.06, z0, z1, GOLD))
    part.add_bm(bm_box(HX - 0.06, HX + o, -HY + 0.06, HY - 0.06, z0, z1, GOLD))
    # moraillon (partie mobile du fermoir) : bloc d'attache + languette + anneau
    part.add_bm(bm_box(-0.2, 0.2, -HY - 0.165, -HY - 0.03, BODY_H + 0.05, BODY_H + 0.26, GOLD, bevel=0.012))
    part.add_bm(bm_box(-0.17, 0.17, -HY - 0.165, -HY - 0.095, 1.5, BODY_H + 0.2, GOLD, bevel=0.012))
    part.add_bm(bm_cyl((0, -HY - 0.165, 1.63), (0, -1, 0), 0.07, 0.05, 0.05, 8, GOLD, base_on_center=True))
    # charnières (feuilles côté couvercle)
    for hx in (-1.9, 1.9):
        part.add_bm(bm_box(hx - 0.15, hx + 0.15, HY - 0.02, HINGE.y, BODY_H + 0.07, BODY_H + 0.4, GOLD))
    return part


def project_uv(co, ax, sg):
    span = BOUND_HI - BOUND_LO

    def nrm(c, i, s):
        return (c[i] - BOUND_LO[i]) / span[i] if s > 0 else (BOUND_HI[i] - c[i]) / span[i]

    if ax == 0:
        return nrm(co, 1, sg), nrm(co, 2, 1)
    if ax == 1:
        return nrm(co, 0, -sg), nrm(co, 2, 1)
    return nrm(co, 0, 1), nrm(co, 1, sg)


def part_to_mesh(part, name, offset=Vector((0, 0, 0))):
    bm = bmesh.new()
    vs = [bm.verts.new(v - offset) for v in part.verts]
    for idx, tag in part.faces:
        f = bm.faces.new([vs[i] for i in idx])
        f.material_index = tag
    bm.normal_update()
    uv = bm.loops.layers.uv.new("UVMap")
    for f in bm.faces:
        n = f.normal
        ax = max(range(3), key=lambda i: abs(n[i]))
        sg = 1 if n[ax] >= 0 else -1
        u0, v0, u1, v1 = REGIONS[f.material_index]
        for lp in f.loops:
            s, t = project_uv(lp.vert.co + offset, ax, sg)
            s, t = min(max(s, 0.0), 1.0), min(max(t, 0.0), 1.0)
            lp[uv].uv = (u0 + M + s * (u1 - u0 - 2 * M), v0 + M + t * (v1 - v0 - 2 * M))
    bmesh.ops.triangulate(bm, faces=bm.faces, quad_method='BEAUTY', ngon_method='BEAUTY')
    for f in bm.faces:
        f.material_index = 0
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    me.validate()
    return me


# ======================================================================================
# 3. MATÉRIAU
# ======================================================================================
def build_material(paths):
    mat = bpy.data.materials.new("M_Chest")
    try:
        mat.use_nodes = True
    except Exception:
        pass
    nt = mat.node_tree
    bsdf = next(n for n in nt.nodes if n.type == 'BSDF_PRINCIPLED')

    def img_node(key, y, data):
        img = bpy.data.images.load(paths[key], check_existing=True)
        img.name = "Chest_" + key
        if data:
            for cs in ("Non-Color", "Raw", "Generic Data"):
                try:
                    img.colorspace_settings.name = cs
                    break
                except Exception:
                    continue
        n = nt.nodes.new("ShaderNodeTexImage")
        n.image = img
        n.label = key
        n.location = (-600, y)
        return n

    c = img_node("Color", 300, False)
    m = img_node("Metalness", 0, True)
    r = img_node("Roughness", -300, True)
    nrm = img_node("Normal", -600, True)
    nm = nt.nodes.new("ShaderNodeNormalMap")
    nm.location = (-250, -600)
    nt.links.new(c.outputs["Color"], bsdf.inputs["Base Color"])
    nt.links.new(m.outputs["Color"], bsdf.inputs["Metallic"])
    nt.links.new(r.outputs["Color"], bsdf.inputs["Roughness"])
    nt.links.new(nrm.outputs["Color"], nm.inputs["Color"])
    nt.links.new(nm.outputs["Normal"], bsdf.inputs["Normal"])
    return mat


# ======================================================================================
# 4. ANIMATION (courbes calculées image par image)
# ======================================================================================
def ease(kind, x):
    if kind == "lin":
        return x
    if kind == "outQuad":
        return 1 - (1 - x) ** 2
    if kind == "inQuad":
        return x * x
    if kind == "outCubic":
        return 1 - (1 - x) ** 3
    if kind == "inCubic":
        return x ** 3
    if kind == "inOutSine":
        return 0.5 - 0.5 * math.cos(math.pi * x)
    raise ValueError(kind)


# (image_début, image_fin, angle_début, angle_fin, easing)
OPEN_SEGS = [
    (1, 6, 0.0, 0.0, "lin"),          # fermé
    (6, 9, 0.0, 5.0, "outQuad"),      # anticipation : petit soulèvement
    (9, 12, 5.0, 0.3, "inQuad"),      # retombe (« toc »)
    (12, 26, 0.3, 112.0, "outCubic"),  # ouverture franche
    (26, 32, 112.0, 101.0, "inOutSine"),  # rebond
    (32, 38, 101.0, 107.0, "inOutSine"),
    (38, 44, 107.0, 104.3, "inOutSine"),
    (44, 49, 104.3, 105.0, "inOutSine"),  # stabilisation
    (49, 54, 105.0, 105.0, "lin"),
]
CLOSE_SEGS = [
    (1, 7, 105.0, 111.0, "outQuad"),   # anticipation : on pousse un peu plus loin
    (7, 20, 111.0, 0.0, "inCubic"),    # chute accélérée
    (20, 23, 0.0, 4.0, "outQuad"),     # rebond sur le corps
    (23, 26, 4.0, 0.0, "inQuad"),
    (26, 28, 0.0, 1.0, "outQuad"),
    (28, 30, 1.0, 0.0, "inQuad"),
    (30, 36, 0.0, 0.0, "lin"),
]


def curve(segs):
    out = {}
    for (f0, f1, a0, a1, kind) in segs:
        for f in range(f0, f1 + 1):
            x = (f - f0) / (f1 - f0)
            out[f] = a0 + (a1 - a0) * ease(kind, x)
    return out


# ======================================================================================
# 5. SCÈNE
# ======================================================================================
def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.fps = FPS
    scene.render.fps_base = 1.0
    scene.unit_settings.system = 'METRIC'
    scene.unit_settings.scale_length = 0.01
    try:
        scene.unit_settings.length_unit = 'CENTIMETERS'
    except Exception:
        pass
    bpy.context.preferences.edit.keyframe_new_interpolation_type = 'LINEAR'
    bpy.context.preferences.filepaths.save_version = 0   # pas de .blend1

    report = {"blender": bpy.app.version_string}
    paths = build_textures()
    mat = build_material(paths)

    base_part, lid_part = build_base(), build_lid()

    # --- version statique ---
    col_static = bpy.data.collections.new("Chest_Static")
    scene.collection.children.link(col_static)
    base_me = part_to_mesh(base_part, "Chest_Base")
    lid_me = part_to_mesh(lid_part, "Chest_Lid", offset=HINGE)   # pivot = charnière
    base_me.materials.append(mat)
    lid_me.materials.append(mat)
    ob_base = bpy.data.objects.new("Chest_Base", base_me)
    ob_lid = bpy.data.objects.new("Chest_Lid", lid_me)
    ob_lid.location = HINGE
    col_static.objects.link(ob_base)
    col_static.objects.link(ob_lid)

    # --- version riggée ---
    col_rig = bpy.data.collections.new("Chest_Rigged")
    scene.collection.children.link(col_rig)
    arm = bpy.data.armatures.new("Chest_Rig")
    rig = bpy.data.objects.new("Chest_Rig", arm)
    col_rig.objects.link(rig)
    bpy.context.view_layer.objects.active = rig
    rig.select_set(True)
    bpy.ops.object.mode_set(mode='EDIT')
    eb_root = arm.edit_bones.new("Root")
    eb_root.head = (0, 0, 0)
    eb_root.tail = (0, 0, 0.8)
    eb_root.roll = 0.0
    eb_lid = arm.edit_bones.new("Lid_Hinge")
    eb_lid.head = HINGE
    eb_lid.tail = HINGE + Vector((-0.8, 0, 0))   # axe Y local de l'os = -X monde = axe de charnière
    eb_lid.roll = 0.0
    eb_lid.parent = eb_root
    eb_lid.use_connect = False
    bpy.ops.object.mode_set(mode='OBJECT')
    rig.select_set(False)

    skins = {}
    for name, part, bone in (("Chest_Base_Skin", base_part, "Root"), ("Chest_Lid_Skin", lid_part, "Lid_Hinge")):
        me = part_to_mesh(part, name)
        me.materials.append(mat)
        ob = bpy.data.objects.new(name, me)
        col_rig.objects.link(ob)
        ob.parent = rig
        vg = ob.vertex_groups.new(name=bone)
        vg.add(list(range(len(me.vertices))), 1.0, 'REPLACE')
        mod = ob.modifiers.new("Armature", 'ARMATURE')
        mod.object = rig
        skins[bone] = ob

    # --- actions ---
    rig.animation_data_create()
    pb = rig.pose.bones["Lid_Hinge"]
    pb.rotation_mode = 'XYZ'
    proot = rig.pose.bones["Root"]
    proot.rotation_mode = 'XYZ'
    actions = {}
    for act_name, segs in (("Chest_Open", OPEN_SEGS), ("Chest_Close", CLOSE_SEGS)):
        rig.animation_data.action = None
        crv = curve(segs)
        for f, ang in sorted(crv.items()):
            pb.rotation_euler = (0.0, math.radians(ang), 0.0)
            pb.keyframe_insert("rotation_euler", frame=f, group="Lid_Hinge")
            pb.location = (0, 0, 0)
            pb.keyframe_insert("location", frame=f, group="Lid_Hinge")
        for f in (min(crv), max(crv)):
            proot.rotation_euler = (0, 0, 0)
            proot.location = (0, 0, 0)
            proot.keyframe_insert("rotation_euler", frame=f, group="Root")
            proot.keyframe_insert("location", frame=f, group="Root")
        act = rig.animation_data.action
        act.name = act_name
        act.use_fake_user = True
        actions[act_name] = (act, min(crv), max(crv), crv)

    def use_action(name):
        act, f0, f1, crv = actions[name]
        ad = rig.animation_data
        ad.action = act
        if hasattr(ad, "action_slot") and ad.action_slot is None and len(getattr(act, "slots", [])):
            ad.action_slot = act.slots[0]
        scene.frame_start, scene.frame_end = f0, f1
        return f0, f1, crv

    # --- vérifications ---
    dg = bpy.context.evaluated_depsgraph_get()

    def lid_world_verts():
        ev = skins["Lid_Hinge"].evaluated_get(dg)
        me = ev.to_mesh()
        mw = ev.matrix_world
        pts = [mw @ v.co for v in me.vertices]
        ev.to_mesh_clear()
        return pts

    checks = {}
    for name in ("Chest_Open", "Chest_Close"):
        f0, f1, crv = use_action(name)
        worst = 0
        for f in range(f0, f1 + 1):
            scene.frame_set(f)
            dg = bpy.context.evaluated_depsgraph_get()
            pts = lid_world_verts()
            bad = sum(1 for p in pts if -HX < p.x < HX and -HY < p.y < HY and 0.0 < p.z < BODY_H - 1e-3)
            worst = max(worst, bad)
        scene.frame_set(f1)
        dg = bpy.context.evaluated_depsgraph_get()
        pts = lid_world_verts()
        checks[name] = {"frames": [f0, f1], "max_lid_verts_inside_body": worst,
                        "final_angle_deg": crv[f1],
                        "lid_max_z_end": max(p.z for p in pts), "lid_min_z_end": min(p.z for p in pts)}
    # direction d'ouverture : l'avant du couvercle doit monter et partir vers l'arrière
    use_action("Chest_Open")
    scene.frame_set(1)
    dg = bpy.context.evaluated_depsgraph_get()
    p_closed = lid_world_verts()
    scene.frame_set(26)
    dg = bpy.context.evaluated_depsgraph_get()
    p_open = lid_world_verts()
    i_front = min(range(len(p_closed)), key=lambda i: p_closed[i].y)
    checks["front_vertex_closed"] = list(p_closed[i_front])
    checks["front_vertex_at_peak"] = list(p_open[i_front])
    checks["opens_backward"] = p_open[i_front].z > p_closed[i_front].z and p_open[i_front].y > p_closed[i_front].y
    report["checks"] = checks

    def bbox(obs):
        pts = [o.matrix_world @ v.co for o in obs for v in o.data.vertices]
        lo = Vector((min(p[i] for p in pts) for i in range(3)))
        hi = Vector((max(p[i] for p in pts) for i in range(3)))
        return [round(x, 4) for x in lo], [round(x, 4) for x in hi]

    scene.frame_set(1)
    report["triangles"] = {"Chest_Base": len(base_me.polygons), "Chest_Lid": len(lid_me.polygons),
                           "total": len(base_me.polygons) + len(lid_me.polygons)}
    report["bbox_static"] = bbox([ob_base, ob_lid])
    report["lid_pivot"] = list(ob_lid.location)

    # --- exports FBX ---
    def select_only(obs):
        for o in bpy.context.view_layer.objects:
            o.select_set(False)
        for o in obs:
            o.select_set(True)
        bpy.context.view_layer.objects.active = obs[0]

    common = dict(
        use_selection=True, apply_unit_scale=True, apply_scale_options='FBX_SCALE_NONE',
        global_scale=1.0, axis_forward='-Z', axis_up='Y', use_space_transform=True,
        bake_space_transform=False, use_mesh_modifiers=True, mesh_smooth_type='FACE',
        use_tspace=True, add_leaf_bones=False, primary_bone_axis='Y', secondary_bone_axis='X',
        use_armature_deform_only=False, armature_nodetype='NULL', path_mode='RELATIVE',
        embed_textures=False,
    )
    scene.frame_set(1)
    select_only([ob_base, ob_lid])
    bpy.ops.export_scene.fbx(filepath=os.path.join(OUT, "Chest_Static.fbx"),
                             object_types={'MESH'}, bake_anim=False, **common)

    for fname, act in (("Chest_Animated.fbx", "Chest_Open"), ("Chest_Animated_Close.fbx", "Chest_Close")):
        use_action(act)
        scene.frame_set(scene.frame_start)
        select_only([rig, skins["Root"], skins["Lid_Hinge"]])
        # Armature modifier non appliqué : le FBX exporte le skin (poids) + l'animation de l'os
        c2 = dict(common)
        c2["use_mesh_modifiers"] = False
        bpy.ops.export_scene.fbx(filepath=os.path.join(OUT, fname),
                                 object_types={'ARMATURE', 'MESH'},
                                 bake_anim=True, bake_anim_use_all_bones=True,
                                 bake_anim_use_nla_strips=False, bake_anim_use_all_actions=False,
                                 bake_anim_force_startend_keying=True, bake_anim_step=1.0,
                                 bake_anim_simplify_factor=0.0, **c2)

    # --- rendus de prévisualisation ---
    col_static.hide_render = True
    col_static.hide_viewport = True
    preview_scene(scene)
    use_action("Chest_Open")
    for fname, frame, cam_loc in (("Preview_Closed.png", 1, (7.8, -10.0, 6.2)),
                                  ("Preview_Open.png", 54, (7.4, -11.6, 9.6))):
        scene.frame_set(frame)
        cam = scene.camera
        cam.location = cam_loc
        target = Vector((0, 0.15, 1.55)) if frame == 1 else Vector((0, 0.6, 2.2))
        cam.rotation_euler = (target - cam.location).to_track_quat('-Z', 'Y').to_euler()
        scene.render.filepath = os.path.join(OUT, fname)
        bpy.ops.render.render(write_still=True)
    col_static.hide_viewport = False
    use_action("Chest_Open")
    scene.frame_set(1)

    # --- sauvegarde ---
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "Chest_LowPoly.blend"), relative_remap=True)
    with open(os.path.join(OUT, "build_report.json"), "w", encoding="utf-8") as f:
        json.dump(report, f, indent=2, default=str)
    print("BUILD_REPORT", json.dumps(report, default=str))


def preview_scene(scene):
    # sol
    me = bpy.data.meshes.new("Preview_Ground")
    s = 30.0
    me.from_pydata([(-s, -s, 0), (s, -s, 0), (s, s, 0), (-s, s, 0)], [], [(0, 1, 2, 3)])
    gm = bpy.data.materials.new("M_Preview_Ground")
    try:
        gm.use_nodes = True
    except Exception:
        pass
    gb = next(n for n in gm.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    gb.inputs["Base Color"].default_value = (0.16, 0.2, 0.14, 1)
    gb.inputs["Roughness"].default_value = 0.9
    me.materials.append(gm)
    col = bpy.data.collections.new("Preview_Only")
    scene.collection.children.link(col)
    g = bpy.data.objects.new("Preview_Ground", me)
    col.objects.link(g)
    # monde (dégradé pour donner des reflets à l'or)
    w = bpy.data.worlds.new("Preview_World")
    scene.world = w
    try:
        w.use_nodes = True
    except Exception:
        pass
    nt = w.node_tree
    bg = next(n for n in nt.nodes if n.type == 'BACKGROUND')
    tc = nt.nodes.new("ShaderNodeTexCoord")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ")
    ramp = nt.nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].position = 0.45
    ramp.color_ramp.elements[0].color = (0.30, 0.26, 0.22, 1)
    ramp.color_ramp.elements[1].position = 0.75
    ramp.color_ramp.elements[1].color = (0.55, 0.70, 1.0, 1)
    mr = nt.nodes.new("ShaderNodeMapRange")
    mr.inputs["From Min"].default_value = -1.0
    mr.inputs["From Max"].default_value = 1.0
    nt.links.new(tc.outputs["Generated"], sep.inputs[0])
    nt.links.new(sep.outputs["Z"], mr.inputs["Value"])
    nt.links.new(mr.outputs["Result"], ramp.inputs["Fac"])
    nt.links.new(ramp.outputs["Color"], bg.inputs["Color"])
    bg.inputs["Strength"].default_value = 0.8
    # lumières
    sun = bpy.data.lights.new("Preview_Sun", 'SUN')
    sun.energy = 3.2
    sun.angle = math.radians(4)
    so = bpy.data.objects.new("Preview_Sun", sun)
    so.rotation_euler = (math.radians(50), math.radians(10), math.radians(30))
    col.objects.link(so)
    area = bpy.data.lights.new("Preview_Fill", 'AREA')
    area.energy = 1500
    area.size = 6
    ao = bpy.data.objects.new("Preview_Fill", area)
    ao.location = (-7, -6, 7)
    ao.rotation_euler = (Vector((0, 0, 1.5)) - ao.location).to_track_quat('-Z', 'Y').to_euler()
    col.objects.link(ao)
    # caméra
    cd = bpy.data.cameras.new("Preview_Cam")
    cd.lens = 50
    cd.clip_start = 0.1
    cd.clip_end = 500
    cam = bpy.data.objects.new("Preview_Cam", cd)
    col.objects.link(cam)
    scene.camera = cam
    # rendu
    scene.render.engine = 'CYCLES'
    scene.cycles.device = 'CPU'
    scene.cycles.samples = 96
    try:
        scene.cycles.use_denoising = True
    except Exception:
        pass
    scene.render.resolution_x = 1280
    scene.render.resolution_y = 960
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = 'PNG'


if __name__ == "__main__":
    main()
