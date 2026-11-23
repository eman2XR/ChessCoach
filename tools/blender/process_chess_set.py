"""Prepare the Poly Haven chess set (CC0) for RealityKit.

Usage:
  Blender -b --factory-startup --disable-autoexec --python process_chess_set.py -- \
      <chess_set.gltf> <output_dir>

The source layout puts White on +Y. The script turns the set 180 degrees so that,
after the Y-up conversion, White sits on +Z (nearest the player) and files a to h
run along +X. It keeps the board and one template per piece kind and color, moves
each template's origin to the center of its base, and exports geometry only.
Materials are built in the app from the textures written next to the USDZ, so the
packed ARM maps are split into separate ambient occlusion, roughness and metallic maps.

Output:
  <output_dir>/ChessSet.usdz
  <output_dir>/Textures/<surface>_{basecolor,normal}.jpg
  <output_dir>/Textures/<surface>_{ao,roughness,metallic}.png
  <output_dir>/chess_set_metrics.json
"""

import json
import math
import os
import shutil
import sys

import bpy
import mathutils
import numpy as np

TEMPLATE_SOURCES = {
    "white_king": "piece_king_white",
    "white_queen": "piece_queen_white",
    "white_rook": "piece_rook_white_01",
    "white_bishop": "piece_bishop_white_01",
    "white_knight": "piece_knight_white_01",
    "white_pawn": "piece_pawn_white_01",
    "black_king": "piece_king_black",
    "black_queen": "piece_queen_black",
    "black_rook": "piece_rook_black_01",
    "black_bishop": "piece_bishop_black_01",
    "black_knight": "piece_knight_black_01",
    "black_pawn": "piece_pawn_black_01",
}

TEXTURE_SURFACES = {
    "board": "chess_set_board",
    "pieces_white": "chess_set_pieces_white",
    "pieces_black": "chess_set_pieces_black",
}


def world_points(obj):
    matrix = obj.matrix_world
    return np.array([tuple(matrix @ v.co) for v in obj.data.vertices])


def measure_square_size(objects):
    xs = sorted(world_points(objects[f"piece_pawn_white_0{i}"]).mean(axis=0)[0] for i in range(1, 9))
    return (xs[-1] - xs[0]) / 7.0


def bake_to_origin(obj, new_name):
    """Applies the world transform to the mesh and moves its base center to the origin."""
    obj.data.transform(obj.matrix_world)
    obj.matrix_world = mathutils.Matrix.Identity(4)
    points = np.array([tuple(v.co) for v in obj.data.vertices])
    low, high = points.min(axis=0), points.max(axis=0)
    offset = mathutils.Vector((-(low[0] + high[0]) / 2.0, -(low[1] + high[1]) / 2.0, -low[2]))
    obj.data.transform(mathutils.Matrix.Translation(offset))
    obj.name = new_name
    obj.data.name = new_name
    size = high - low
    return {"width": float(size[0]), "depth": float(size[1]), "height": float(size[2])}


def facing_direction(obj):
    """Horizontal offset of the upper part of a mesh from its base center, used to find where a knight looks."""
    points = np.array([tuple(v.co) for v in obj.data.vertices])
    top = points[points[:, 2] > 0.75 * points[:, 2].max()]
    centroid = top.mean(axis=0)
    return float(centroid[0]), float(centroid[1])


def write_channel(pixels, width, height, channel, path):
    data = np.empty((height * width, 4), dtype=np.float32)
    data[:, 0] = pixels[:, channel]
    data[:, 1] = pixels[:, channel]
    data[:, 2] = pixels[:, channel]
    data[:, 3] = 1.0
    image = bpy.data.images.new(os.path.basename(path), width, height, alpha=False)
    image.colorspace_settings.name = "Non-Color"
    image.pixels.foreach_set(data.ravel())
    image.filepath_raw = path
    image.file_format = "PNG"
    image.save()


def export_textures(source_dir, output_dir):
    os.makedirs(output_dir, exist_ok=True)
    for surface, prefix in TEXTURE_SURFACES.items():
        names = os.listdir(source_dir)
        diffuse = next(n for n in names if n.startswith(prefix + "_diff_"))
        normal = next(n for n in names if n.startswith(prefix + "_nor_gl_"))
        packed = next(n for n in names if n.startswith(prefix + "_arm_"))
        shutil.copyfile(os.path.join(source_dir, diffuse), os.path.join(output_dir, f"{surface}_basecolor.jpg"))
        shutil.copyfile(os.path.join(source_dir, normal), os.path.join(output_dir, f"{surface}_normal.jpg"))

        image = bpy.data.images.load(os.path.join(source_dir, packed))
        image.colorspace_settings.name = "Non-Color"
        width, height = image.size
        pixels = np.empty(width * height * 4, dtype=np.float32)
        image.pixels.foreach_get(pixels)
        pixels = pixels.reshape(-1, 4)
        for channel, suffix in ((0, "ao"), (1, "roughness"), (2, "metallic")):
            write_channel(pixels, width, height, channel, os.path.join(output_dir, f"{surface}_{suffix}.png"))
        print("TEXTURES", surface, width, height)


def main():
    args = sys.argv[sys.argv.index("--") + 1:]
    gltf_path, output_dir = os.path.abspath(args[0]), os.path.abspath(args[1])
    os.makedirs(output_dir, exist_ok=True)

    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=gltf_path)
    objects = bpy.data.objects

    square_size = measure_square_size(objects)
    board_points = world_points(objects["board"])
    board_low, board_high = board_points.min(axis=0), board_points.max(axis=0)

    turn = mathutils.Matrix.Rotation(math.pi, 4, "Z")
    for obj in list(objects):
        obj.matrix_world = turn @ obj.matrix_world

    keep = set(TEMPLATE_SOURCES.values()) | {"board"}
    for obj in list(objects):
        if obj.name not in keep:
            bpy.data.objects.remove(obj, do_unlink=True)

    templates = {}
    for new_name, source in TEMPLATE_SOURCES.items():
        templates[new_name] = bake_to_origin(objects[source], new_name)
    board_size = bake_to_origin(objects["board"], "board")

    for name in ("white_knight", "black_knight"):
        x, y = facing_direction(objects[name])
        print(f"FACING {name} x={x * 100:.2f}cm y={y * 100:.2f}cm (Blender axes after the turn, White on -Y)")

    for obj in objects:
        obj.data.materials.clear()

    usdz_path = os.path.join(output_dir, "ChessSet.usdz")
    bpy.ops.wm.usd_export(
        filepath=usdz_path,
        check_existing=False,
        export_materials=False,
        export_uvmaps=True,
        rename_uvmaps=True,
        export_normals=True,
        export_animation=False,
        export_lights=False,
        export_cameras=False,
        convert_orientation=True,
        export_global_forward_selection="NEGATIVE_Z",
        export_global_up_selection="Y",
        merge_parent_xform=True,
        root_prim_path="/ChessSet",
        convert_scene_units="METERS",
    )
    print("EXPORTED", usdz_path)

    export_textures(os.path.join(os.path.dirname(gltf_path), "textures"), os.path.join(output_dir, "Textures"))

    metrics = {
        "source": "Poly Haven 'Chess Set' by Riley Queen (CC0)",
        "units": "meters, Y up, White on +Z, files a to h along +X",
        "squareSize": square_size,
        "boardWidth": board_size["width"],
        "boardThickness": board_size["height"],
        "boardTop": float(board_high[2] - board_low[2]),
        "pieceHeights": {name: size["height"] for name, size in templates.items()},
        "pieceBaseDiameters": {name: min(size["width"], size["depth"]) for name, size in templates.items()},
    }
    with open(os.path.join(output_dir, "chess_set_metrics.json"), "w") as handle:
        json.dump(metrics, handle, indent=2, sort_keys=True)
    print("METRICS", json.dumps(metrics, sort_keys=True))


main()
