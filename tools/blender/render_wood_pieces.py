"""Renders the exported wooden piece templates in a row, close up, to check their shading.

Usage: Blender -b --factory-startup --python render_wood_pieces.py -- <WoodSet.usdz> <output.png>
"""
import math
import sys

import bpy
import mathutils

args = sys.argv[sys.argv.index("--") + 1:]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.wm.usd_import(filepath=args[0])
names = sys.argv[sys.argv.index("--") + 3:] or ["white_king", "white_queen", "white_bishop", "white_knight", "white_rook", "white_pawn"]
meshes = [o for o in bpy.data.objects if o.type == "MESH"]
print("IMPORTED", sorted(o.name for o in meshes))
for o in meshes:
    o.hide_render = True
for index, name in enumerate(names):
    obj = next((o for o in meshes if o.name.startswith(name)), None)
    if obj is None:
        print("MISSING", name)
        continue
    obj.hide_render = False
    obj.location = (index * 0.07 - 0.035 * (len(names) - 1), 0, 0)
    print("SMOOTH", name, sum(p.use_smooth for p in obj.data.polygons), "of", len(obj.data.polygons))
scene = bpy.context.scene
scene.render.engine = "BLENDER_WORKBENCH"
scene.display.shading.light = "STUDIO"
scene.display.shading.color_type = "SINGLE"
scene.display.shading.single_color = (0.85, 0.82, 0.75)
scene.display.shading.show_backface_culling = True
scene.render.resolution_x, scene.render.resolution_y = 1800, 700
camera = bpy.data.objects.new("camera", bpy.data.cameras.new("camera"))
scene.collection.objects.link(camera)
camera.location = (0, -0.36, 0.09)
camera.rotation_euler = (math.radians(82), 0, 0)
camera.data.lens = 50
scene.camera = camera
scene.render.filepath = args[1]
bpy.ops.render.render(write_still=True)
