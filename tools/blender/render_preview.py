"""Render preview images of a chess set glTF for visual checks.

Usage:
  Blender -b --factory-startup --disable-autoexec --python render_preview.py -- \
      <model.gltf> <environment.hdr> <output_dir>

Writes player_view.png (seated eye height on the +Y side) and top_view.png.
"""

import math
import os
import sys

import bpy
import mathutils


def look_at(obj, target):
    direction = mathutils.Vector(target) - obj.location
    obj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()


def add_camera(name, location, target, lens):
    data = bpy.data.cameras.new(name)
    data.lens = lens
    data.clip_start = 0.01
    camera = bpy.data.objects.new(name, data)
    bpy.context.scene.collection.objects.link(camera)
    camera.location = location
    look_at(camera, target)
    return camera


def main():
    args = sys.argv[sys.argv.index("--") + 1:]
    gltf_path, hdr_path, output_dir = args[0], args[1], args[2]
    os.makedirs(output_dir, exist_ok=True)

    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=gltf_path)
    scene = bpy.context.scene

    world = bpy.data.worlds.new("Preview")
    world.use_nodes = True
    nodes = world.node_tree.nodes
    environment = nodes.new("ShaderNodeTexEnvironment")
    environment.image = bpy.data.images.load(hdr_path)
    nodes["Background"].inputs["Strength"].default_value = 1.0
    world.node_tree.links.new(environment.outputs["Color"], nodes["Background"].inputs["Color"])
    scene.world = world

    table = bpy.data.meshes.new("Table")
    table.from_pydata([(-1, -1, 0), (1, -1, 0), (1, 1, 0), (-1, 1, 0)], [], [(0, 1, 2, 3)])
    table_object = bpy.data.objects.new("Table", table)
    table_material = bpy.data.materials.new("TableMaterial")
    table_material.use_nodes = True
    table_material.node_tree.nodes["Principled BSDF"].inputs["Base Color"].default_value = (0.18, 0.12, 0.08, 1)
    table_material.node_tree.nodes["Principled BSDF"].inputs["Roughness"].default_value = 0.6
    table.materials.append(table_material)
    scene.collection.objects.link(table_object)

    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 64
    scene.cycles.use_denoising = True
    scene.render.resolution_x = 1280
    scene.render.resolution_y = 800
    scene.render.image_settings.file_format = "PNG"

    views = {
        "player_view": ((0.0, 0.60, 0.42), (0.0, 0.02, 0.03), 26),
        "top_view": ((0.0, 0.0, 1.05), (0.0, 0.0, 0.0), 35),
    }
    for name, (location, target, lens) in views.items():
        camera = add_camera(name, location, target, lens)
        if name == "top_view":
            camera.rotation_euler = (0.0, 0.0, 0.0)
        scene.camera = camera
        scene.render.filepath = os.path.join(output_dir, name + ".png")
        bpy.ops.render.render(write_still=True)
        print("RENDERED", scene.render.filepath)


main()
