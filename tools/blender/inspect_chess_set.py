"""Print the object hierarchy, sizes and materials of an imported chess set glTF.

Usage:
  Blender -b --factory-startup --disable-autoexec --python inspect_chess_set.py -- <path/to/model.gltf>
"""

import sys

import bpy
import mathutils


def world_bbox(obj):
    points = [obj.matrix_world @ mathutils.Vector(corner) for corner in obj.bound_box]
    low = mathutils.Vector((min(p.x for p in points), min(p.y for p in points), min(p.z for p in points)))
    high = mathutils.Vector((max(p.x for p in points), max(p.y for p in points), max(p.z for p in points)))
    return low, high


def main():
    gltf_path = sys.argv[sys.argv.index("--") + 1]
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=gltf_path)

    print("OBJECT_COUNT", len(bpy.data.objects))
    for obj in sorted(bpy.data.objects, key=lambda o: o.name):
        parent = obj.parent.name if obj.parent else None
        if obj.type != "MESH":
            print(f"{obj.type} {obj.name} parent={parent}")
            continue
        low, high = world_bbox(obj)
        size = (high - low) * 100.0
        center = (low + high) * 50.0
        materials = [slot.material.name if slot.material else None for slot in obj.material_slots]
        print(
            f"MESH {obj.name} parent={parent} data={obj.data.name} users={obj.data.users} "
            f"verts={len(obj.data.vertices)} size_cm=({size.x:.2f},{size.y:.2f},{size.z:.2f}) "
            f"center_cm=({center.x:.2f},{center.y:.2f},{center.z:.2f}) materials={materials}"
        )
    for material in bpy.data.materials:
        print("MATERIAL", material.name)


main()
