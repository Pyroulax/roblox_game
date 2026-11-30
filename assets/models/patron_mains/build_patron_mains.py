# Construction des avant-bras / mains fines du patron + tablier (Blender, bmesh).
# Exécuté dans une scène vide dédiée (fichier neuf), jamais dans la scène ouverte de l'utilisateur.
# Unités : 1 m Blender = 1 stud Roblox. Axes : Blender X = Roblox X ; Blender Z = Roblox Y (haut) ;
# Blender +Y = Roblox -Z (avant). Pose de repos R15 : bras pendant, doigts vers le bas (-Z Blender),
# paume droite vers -X (vers le corps), pouce vers l'avant (+Y Blender).
import bpy, bmesh, json, math, os
from mathutils import Vector, Matrix

OUT = os.environ.get("PATRON_OUT", r"C:\Users\buipa\Downloads\Projet\Roblox\test_avec_blender\assets\models\patron_mains")

COLORS = {
    "Peau": (240, 198, 176),          # peau claire (à valider)
    "Manche": (232, 196, 160),        # beige chemise (Arms.luau)
    "Tablier": (30, 31, 34),          # noir boutique #1E1F22 (à valider)
}

def srgb_to_lin(c):
    c = c / 255.0
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

def make_mat(name, rgb, rough=0.7):
    m = bpy.data.materials.get(name) or bpy.data.materials.new(name)
    m.use_nodes = True
    bsdf = m.node_tree.nodes.get("Principled BSDF")
    col = (srgb_to_lin(rgb[0]), srgb_to_lin(rgb[1]), srgb_to_lin(rgb[2]), 1.0)
    bsdf.inputs["Base Color"].default_value = col
    bsdf.inputs["Roughness"].default_value = rough
    m.diffuse_color = col
    return m

# ---------------------------------------------------------------- outils bmesh
def ring(bm, center, u, v, rx, ry, sides, phase=0.0):
    verts = []
    for i in range(sides):
        a = phase + 2 * math.pi * i / sides
        verts.append(bm.verts.new(center + u * (math.cos(a) * rx) + v * (math.sin(a) * ry)))
    return verts

def tube(bm, sections, sides, cap_start=True, cap_end=True, tip_start=None, tip_end=None):
    """sections : liste de (centre, u, v, rx, ry). Relie les anneaux ; ferme les bouts
    par un sommet (tip_* = point) ou par une face plate."""
    rings = [ring(bm, c, u, v, rx, ry, sides) for (c, u, v, rx, ry) in sections]
    for a, b in zip(rings, rings[1:]):
        for i in range(sides):
            j = (i + 1) % sides
            bm.faces.new((a[i], a[j], b[j], b[i]))
    for r, cap, tip, rev in ((rings[0], cap_start, tip_start, True), (rings[-1], cap_end, tip_end, False)):
        if not cap:
            continue
        if tip is not None:
            t = bm.verts.new(tip)
            for i in range(sides):
                j = (i + 1) % sides
                bm.faces.new((r[j], r[i], t) if not rev else (r[i], r[j], t))
        else:
            bm.faces.new(list(reversed(r)) if rev else r)
    return rings

def frame(direction, ref=Vector((1, 0, 0))):
    d = direction.normalized()
    u = (ref - d * ref.dot(d))
    if u.length < 1e-5:
        u = Vector((0, 1, 0)) - d * d.y
    u.normalize()
    v = d.cross(u).normalized()
    return u, v

def limb(bm, pts, radii, sides, ref=Vector((1, 0, 0)), round_tip=True):
    """Tube le long d'une polyligne ; radii = liste de (rx, ry) (rx selon ref)."""
    secs = []
    for i, p in enumerate(pts):
        if i == 0:
            d = pts[1] - pts[0]
        elif i == len(pts) - 1:
            d = pts[-1] - pts[-2]
        else:
            d = (pts[i + 1] - pts[i - 1])
        u, v = frame(d, ref)
        secs.append((p, u, v, radii[i][0], radii[i][1]))
    tip = None
    if round_tip:
        d = (pts[-1] - pts[-2]).normalized()
        tip = pts[-1] + d * min(radii[-1]) * 0.9
    tube(bm, secs, sides, cap_start=True, cap_end=True, tip_end=tip)

def new_object(name, bm, mat, smooth=True):
    me = bpy.data.meshes.new(name + "_Mesh")
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(me)
    bm.free()
    for p in me.polygons:
        p.use_smooth = smooth
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob

# ---------------------------------------------------------------- main droite
# Origine = centre du poignet. Doigts vers -Z. Paume (intérieur) vers -X. Pouce vers +Y.
def build_hand_right(bm):
    # Paume : section elliptique fine (épaisseur X) et large (Y), légèrement évasée.
    palm = [
        (Vector((0, 0, 0.00)), 0.045, 0.085),
        (Vector((-0.004, 0, -0.06)), 0.050, 0.110),
        (Vector((-0.008, 0, -0.15)), 0.050, 0.130),
        (Vector((-0.010, 0, -0.25)), 0.046, 0.132),
        (Vector((-0.010, 0, -0.285)), 0.042, 0.124),
        (Vector((-0.010, 0, -0.315)), 0.030, 0.100),
    ]
    secs = [(c, Vector((1, 0, 0)), Vector((0, 1, 0)), rx, ry) for c, rx, ry in palm]
    tube(bm, secs, 12)
    # Doigts (index côté pouce +Y -> auriculaire -Y) : base Y, longueur, rayon.
    fingers = [
        (0.090, 0.215, 0.026),   # index
        (0.030, 0.240, 0.027),   # majeur
        (-0.030, 0.225, 0.025),  # annulaire
        (-0.086, 0.175, 0.022),  # auriculaire
    ]
    curl = math.radians(14)  # léger repli vers la paume (-X)
    for y, length, r in fingers:
        base = Vector((-0.010, y * 0.95, -0.270))
        # 3 phalanges, chacune un peu plus repliée.
        pts = [base]
        d = Vector((0, y * 0.12, -1)).normalized()
        seg = [0.42, 0.33, 0.25]
        for k, s in enumerate(seg):
            ang = curl * (k + 1)
            rot = Matrix.Rotation(ang, 3, Vector((0, 1, 0)))  # vers -X
            dd = (rot @ d).normalized()
            pts.append(pts[-1] + dd * (length * s))
        radii = [(r * 0.85, r), (r * 0.82, r * 0.95), (r * 0.75, r * 0.86), (r * 0.66, r * 0.76)]
        limb(bm, pts, radii, 6)
    # Pouce : part du bord +Y près du poignet, vers l'avant/bas et vers la paume.
    # Éminence thénar (base charnue du pouce), noyée dans la paume.
    limb(bm, [Vector((-0.018, 0.040, -0.030)), Vector((-0.032, 0.085, -0.090)), Vector((-0.045, 0.115, -0.125))],
         [(0.040, 0.045), (0.042, 0.042), (0.034, 0.034)], 8)
    tb = Vector((-0.045, 0.115, -0.125))
    p1 = tb + Vector((-0.030, 0.030, -0.070))
    p2 = p1 + Vector((-0.032, 0.012, -0.065))
    p3 = p2 + Vector((-0.028, 0.000, -0.050))
    limb(bm, [tb, p1, p2, p3], [(0.032, 0.034), (0.027, 0.029), (0.024, 0.026), (0.021, 0.023)], 6)

# ---------------------------------------------------------------- avant-bras droit
# Origine = coude (haut), poignet en (0,0,-L).
FOREARM_LEN = 1.0
def build_forearm_right(bm):
    L = FOREARM_LEN
    prof = [
        (0.00, 0.105, 0.115),
        (0.25, 0.110, 0.118),
        (0.50, 0.095, 0.100),
        (0.75, 0.072, 0.082),
        (0.94, 0.056, 0.082),
        (1.00, 0.050, 0.085),
    ]
    secs = [(Vector((0, 0, -L * t)), Vector((1, 0, 0)), Vector((0, 1, 0)), rx, ry) for t, rx, ry in prof]
    tube(bm, secs, 12)

def build_sleeve_right(bm):
    # Manche retroussée : tube autour du haut de l'avant-bras + bourrelet roulé au bas.
    L = FOREARM_LEN
    prof = [
        (-0.06, 0.128, 0.138),
        (0.20, 0.130, 0.138),
        (0.36, 0.124, 0.130),
    ]
    secs = [(Vector((0, 0, -L * t)), Vector((1, 0, 0)), Vector((0, 1, 0)), rx, ry) for t, rx, ry in prof]
    tube(bm, secs, 14)
    # Bourrelet (manche roulée) : anneau plus épais, profil en losange arrondi.
    roll = [
        (0.33, 0.130, 0.140),
        (0.36, 0.150, 0.160),
        (0.41, 0.152, 0.162),
        (0.45, 0.128, 0.136),
    ]
    secs = [(Vector((0, 0, -L * t)), Vector((1, 0, 0)), Vector((0, 1, 0)), rx, ry) for t, rx, ry in roll]
    tube(bm, secs, 14)
    # Pli du roulé (petite couture en relief).
    secs = [(Vector((0, 0, -L * t)), Vector((1, 0, 0)), Vector((0, 1, 0)), rx, ry) for t, rx, ry in
            [(0.375, 0.150, 0.160), (0.385, 0.158, 0.168), (0.395, 0.150, 0.160)]]
    tube(bm, secs, 14)

def mirror_x(bm):
    bmesh.ops.scale(bm, vec=Vector((-1, 1, 1)), verts=bm.verts)
    bmesh.ops.reverse_faces(bm, faces=bm.faces)

# ---------------------------------------------------------------- tablier (devant)
def build_apron(bm):
    # Tablier de boucher/épicier, plan légèrement bombé, face avant vers +Y Blender (= -Z Roblox).
    # Origine = centre de la taille (cordon). Bavette en haut, jupe en bas.
    thick = 0.02
    def panel(rows):
        # rows : liste (z, demi-largeur, avance y) du haut vers le bas ; 4 colonnes, bombé.
        cols = 4
        grid_f, grid_b = [], []
        for z, hw, y in rows:
            rf, rb = [], []
            for i in range(cols + 1):
                t = -1 + 2 * i / cols
                x = t * hw
                bulge = (1 - t * t) * 0.05
                rf.append(bm.verts.new(Vector((x, y + bulge + thick, z))))
                rb.append(bm.verts.new(Vector((x, y + bulge, z))))
            grid_f.append(rf); grid_b.append(rb)
        n = len(rows)
        for r in range(n - 1):
            for i in range(cols):
                bm.faces.new((grid_f[r][i], grid_f[r + 1][i], grid_f[r + 1][i + 1], grid_f[r][i + 1]))
                bm.faces.new((grid_b[r][i + 1], grid_b[r + 1][i + 1], grid_b[r + 1][i], grid_b[r][i]))
        # bords
        for r in range(n - 1):
            bm.faces.new((grid_f[r][0], grid_b[r][0], grid_b[r + 1][0], grid_f[r + 1][0]))
            bm.faces.new((grid_f[r + 1][cols], grid_b[r + 1][cols], grid_b[r][cols], grid_f[r][cols]))
        for i in range(cols):
            bm.faces.new((grid_f[0][i + 1], grid_b[0][i + 1], grid_b[0][i], grid_f[0][i]))
            bm.faces.new((grid_f[n - 1][i], grid_b[n - 1][i], grid_b[n - 1][i + 1], grid_f[n - 1][i + 1]))
    # Torse R15 ~2 studs de large ; avant du torse ~ y=0.5 depuis le centre.
    panel([
        (1.05, 0.38, 0.52),   # haut de bavette
        (0.55, 0.45, 0.55),
        (0.05, 0.80, 0.58),   # taille
        (-0.60, 0.88, 0.60),
        (-1.35, 0.92, 0.60),  # bas (mi-cuisse)
    ])
    # Cordon de taille (tube autour du torse, côtés + dos).
    # cordon : anneau elliptique simple autour de la taille
    secs = []
    for k in range(17):
        a = 2 * math.pi * k / 16
        c = Vector((math.cos(a) * 1.02, math.sin(a) * 0.55 + 0.04, 0.05))
        d = Vector((-math.sin(a) * 1.02, math.cos(a) * 0.55, 0)).normalized()
        u = Vector((0, 0, 1)); v = d.cross(u).normalized()
        secs.append((c, u, v, 0.025, 0.012))
    rings = [ring(bm, c, u, v, rx, ry, 6) for (c, u, v, rx, ry) in secs[:-1]]
    for i in range(len(rings)):
        a, b = rings[i], rings[(i + 1) % len(rings)]
        for s in range(6):
            t = (s + 1) % 6
            bm.faces.new((a[s], a[t], b[t], b[s]))
    # Bretelle de cou : deux tubes du haut de la bavette vers le dos du cou.
    for sx in (-1, 1):
        p0 = Vector((sx * 0.33, 0.55, 1.05))
        p1 = Vector((sx * 0.30, 0.35, 1.25))
        p2 = Vector((sx * 0.22, 0.0, 1.32))
        p3 = Vector((sx * 0.12, -0.30, 1.22))
        limb(bm, [p0, p1, p2, p3], [(0.012, 0.03)] * 4, 6, ref=Vector((0, 1, 0)), round_tip=False)
    # Poche ventrale (relief).
    secs = [(Vector((0, 0.67, z)), Vector((1, 0, 0)), Vector((0, 1, 0)), 0.34, 0.03) for z in (-0.15, -0.55)]
    tube(bm, secs, 8)

# ---------------------------------------------------------------- scène
def build_all():
    mats = {k: make_mat(k, v) for k, v in COLORS.items()}
    objs = {}
    # Main droite / gauche (origine poignet)
    bm = bmesh.new(); build_hand_right(bm)
    objs["Main_Droite"] = new_object("Main_Droite", bm, mats["Peau"])
    bm = bmesh.new(); build_hand_right(bm); mirror_x(bm)
    objs["Main_Gauche"] = new_object("Main_Gauche", bm, mats["Peau"])
    # Avant-bras (origine coude)
    bm = bmesh.new(); build_forearm_right(bm)
    objs["AvantBras_Droit"] = new_object("AvantBras_Droit", bm, mats["Peau"])
    bm = bmesh.new(); build_forearm_right(bm); mirror_x(bm)
    objs["AvantBras_Gauche"] = new_object("AvantBras_Gauche", bm, mats["Peau"])
    bm = bmesh.new(); build_sleeve_right(bm)
    objs["Manche_Droite"] = new_object("Manche_Droite", bm, mats["Manche"])
    bm = bmesh.new(); build_sleeve_right(bm); mirror_x(bm)
    objs["Manche_Gauche"] = new_object("Manche_Gauche", bm, mats["Manche"])
    bm = bmesh.new(); build_apron(bm)
    objs["Tablier"] = new_object("Tablier", bm, mats["Tablier"])
    return objs

def place(objs):
    # Disposition « bras pendants » pour l'aperçu : coudes à z=0, poignets z=-1, mains dessous.
    for side, sx in (("Droit", 1), ("Gauche", -1)):
        sd = "Droite" if side == "Droit" else "Gauche"
        objs["AvantBras_" + side].location = (sx * 1.5, 0, 0)
        objs["Manche_" + sd].location = (sx * 1.5, 0, 0)
        objs["Main_" + sd].location = (sx * 1.5, 0, -FOREARM_LEN)
    objs["Tablier"].location = (0, -0.5, 0.0)
