"""Lists the objects in a chess set .blend: name, type, location, size, polygon count and materials."""
import bpy

for obj in sorted(bpy.data.objects, key=lambda o: o.name):
    dims = tuple(round(d, 4) for d in obj.dimensions)
    loc = tuple(round(v, 4) for v in obj.matrix_world.translation)
    polys = len(obj.data.polygons) if obj.type == "MESH" else 0
    mats = [m.name for m in obj.data.materials if m] if obj.type == "MESH" else []
    print(f"OBJ {obj.name!r} {obj.type} parent={obj.parent.name if obj.parent else None} loc={loc} dims={dims} polys={polys} mats={mats}")
for mat in bpy.data.materials:
    nodes = [n.type for n in mat.node_tree.nodes] if mat.use_nodes else []
    print(f"MAT {mat.name!r} nodes={nodes}")
print("UNIT", bpy.context.scene.unit_settings.system, bpy.context.scene.unit_settings.scale_length)
