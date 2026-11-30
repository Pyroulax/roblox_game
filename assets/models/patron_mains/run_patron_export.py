import bpy, os, json, sys
from mathutils import Vector
OUT = r"C:\Users\buipa\Downloads\Projet\Roblox\test_avec_blender\assets\models\patron_mains"
bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene
sc.name = "PatronMains"
ns = {"__name__": "patron"}
exec(open(os.path.join(OUT, "build_patron_mains.py"), encoding="utf-8").read(), ns)
objs = ns["build_all"]()
ns["place"](objs)
bpy.context.view_layer.update()
info = {}
for n, o in objs.items():
    me = o.data
    me.calc_loop_triangles()
    ls = [Vector(c) for c in o.bound_box]
    lmn = Vector((min(v.x for v in ls), min(v.y for v in ls), min(v.z for v in ls)))
    lmx = Vector((max(v.x for v in ls), max(v.y for v in ls), max(v.z for v in ls)))
    nm = sum(1 for e in __import__('bmesh').new().edges)
    info[n] = {"tris": len(me.loop_triangles), "size_blender_xyz": [round(x,3) for x in (lmx-lmn)], "bbox_center_local": [round(x,3) for x in (lmn+lmx)/2], "origin": [round(x,3) for x in o.location]}
bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, "PatronMains.glb"), export_format='GLB', export_apply=True, use_selection=False)
# aperçu : caméra + lumières (Workbench, couleurs matériaux)
cam_d = bpy.data.cameras.new("Apercu_Camera"); cam = bpy.data.objects.new("Apercu_Camera", cam_d); sc.collection.objects.link(cam)
cam.location = (2.2, 5.5, 0.6)
import mathutils
d = Vector((0, -0.3, -0.5)) - cam.location
cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
cam_d.lens = 45
sc.camera = cam
sc.render.engine = 'BLENDER_WORKBENCH'
sc.view_settings.view_transform = "Standard"
w = bpy.data.worlds.new("Apercu_Monde"); w.color = (0.55, 0.58, 0.62); sc.world = w
sc.display.shading.light = 'STUDIO'
sc.display.shading.color_type = 'MATERIAL'
sc.display.shading.show_cavity = True
sc.render.resolution_x = 1200; sc.render.resolution_y = 900
sc.render.filepath = os.path.join(OUT, "apercu.png")
bpy.ops.render.render(write_still=True)
# gros plan main droite
cam.location = (1.5 + 0.9, 0.9, -1.0)
d = Vector((1.5, 0, -1.22)) - cam.location
cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
sc.render.filepath = os.path.join(OUT, "apercu_main.png")
bpy.ops.render.render(write_still=True)
# caméra hors export : supprimée avant la sauvegarde ? non, gardée dans le .blend (export déjà fait)
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "PatronMains.blend"))
json.dump({"info": info, "total": sum(v["tris"] for v in info.values())}, open(os.path.join(r"C:/Users/buipa/AppData/Local/Temp/claude/e06360dad69d67a9/35d79a80-b023-47af-8099-93c3bc3e552f/scratchpad", "info.json"), "w"), indent=1)
# vue paume (côté intérieur, -X) main droite
cam.location = (1.5 - 0.9, 0.5, -1.05)
d = Vector((1.5, 0, -1.25)) - cam.location
cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
sc.render.filepath = os.path.join(OUT, "apercu_paume.png")
bpy.ops.render.render(write_still=True)
bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "PatronMains.blend"))
