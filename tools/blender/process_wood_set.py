"""Prepare Numbian's "Classic wooden chess set" (Sketchfab, CC BY 4.0) for RealityKit.

Usage:
  Blender -b --factory-startup --disable-autoexec <chess.blend> --python process_wood_set.py -- <output_dir> <square_size>

The source puts White on +Y and is about 0.3 m wide. The script keeps the board and one template per piece kind
and color, applies one level of subdivision, scales everything so a square matches the app's square size, turns it
so White sits on +Z after the Y-up conversion, moves each template's origin to the center of its base, and exports
geometry only. The app builds the materials (see tools/textures/make_wood_set.py).

Output: <output_dir>/WoodSet.usdz and <output_dir>/wood_set_metrics.json
"""

import json
import math
import os
import sys

import bmesh
import bpy
import mathutils
import numpy as np

# In the source, "tower" is the rook and "rook" is the bishop; the second color has a "2" suffix and is White.
TEMPLATE_SOURCES = {
    "white_king": "king2", "white_queen": "queen2", "white_rook": "tower2", "white_bishop": "rook2",
    "white_knight": "knight2", "white_pawn": "pawn2",
    "black_king": "king", "black_queen": "queen", "black_rook": "tower", "black_bishop": "rook",
    "black_knight": "knight", "black_pawn": "pawn",
}


def world_points(obj):
    return np.array([tuple(obj.matrix_world @ v.co) for v in obj.data.vertices])


def apply_subdivision(obj, levels):
    """Replaces the mesh with its subdivided version at `levels`."""
    for modifier in obj.modifiers:
        if modifier.type == "SUBSURF":
            modifier.levels = levels
    depsgraph = bpy.context.evaluated_depsgraph_get()
    evaluated = obj.evaluated_get(depsgraph)
    mesh = bpy.data.meshes.new_from_object(evaluated)
    obj.modifiers.clear()
    obj.data = mesh


def face_outward(obj):
    """Makes every face point outward. Some of the source meshes face inward, which RealityKit culls, so the
    pieces looked hollow."""
    mesh = bmesh.new()
    mesh.from_mesh(obj.data)
    # The knight has a small open hole; closing it keeps the piece solid with back faces culled.
    bmesh.ops.holes_fill(mesh, edges=[edge for edge in mesh.edges if edge.is_boundary], sides=0)
    bmesh.ops.recalc_face_normals(mesh, faces=mesh.faces)
    mesh.to_mesh(obj.data)
    mesh.free()
    obj.data.update()


KNIGHT_STYLE = os.environ.get("KNIGHT_STYLE", "weighted")


def soften_knight(obj, style):
    """Shades the knight's flat sides evenly while its edges still roll off softly like the turned pieces:
    face-area weighted normals keep each flat side flat, so smooth shading no longer smudges across it."""
    if style == "sharp":
        obj.data.set_sharp_from_angle(angle=math.radians(40))
        return
    obj.data.set_sharp_from_angle(angle=math.radians(180))
    modifier = obj.modifiers.new("weighted", "WEIGHTED_NORMAL")
    modifier.mode = "FACE_AREA"
    modifier.weight = 100 if style == "weighted" else 50
    modifier.keep_sharp = False
    depsgraph = bpy.context.evaluated_depsgraph_get()
    mesh = bpy.data.meshes.new_from_object(obj.evaluated_get(depsgraph))
    obj.modifiers.clear()
    obj.data = mesh


# The printed grid on the board photo, measured from its dark lines (inner seven of nine), in UV units, and how the
# playing surface maps UVs to the source's board coordinates: x = 0.304 v - 0.1513, y = -0.304 u + 0.15223.
GRID_CENTER_UV = (0.49825, 1 - 0.50755)
GRID_CELL_UV = (0.11002, 0.11118)
SURFACE_UV_SCALE = 0.304


def align_board_grid(board, scale, target_square):
    """Moves and slightly rescales the board so its printed squares sit exactly on the app's squares. The grid is a
    few millimeters off the board's center and its squares are not quite the pieces' spacing."""
    center_x = SURFACE_UV_SCALE * GRID_CENTER_UV[1] - 0.1513
    center_y = -SURFACE_UV_SCALE * GRID_CENTER_UV[0] + 0.15223
    cell_x = SURFACE_UV_SCALE * GRID_CELL_UV[1]
    cell_y = SURFACE_UV_SCALE * GRID_CELL_UV[0]
    # The board was turned twice by half a turn, so its own axes are back where they started.
    shift = mathutils.Matrix.Translation((-center_x * scale, -center_y * scale, 0))
    stretch = mathutils.Matrix.Diagonal((target_square / (cell_x * scale), target_square / (cell_y * scale), 1, 1))
    board.data.transform(stretch @ shift)
    print(f"GRID offset {center_x * scale * 1000:.2f} mm, {center_y * scale * 1000:.2f} mm; square {cell_x * scale * 1000:.2f} x {cell_y * scale * 1000:.2f} mm")


def bake_to_origin(obj, new_name):
    obj.data.transform(obj.matrix_world)
    obj.matrix_world = mathutils.Matrix.Identity(4)
    points = np.array([tuple(v.co) for v in obj.data.vertices])
    low, high = points.min(axis=0), points.max(axis=0)
    offset = mathutils.Vector((-(low[0] + high[0]) / 2.0, -(low[1] + high[1]) / 2.0, -low[2]))
    obj.data.transform(mathutils.Matrix.Translation(offset))
    obj.name = new_name
    obj.data.name = new_name
    size = high - low
    return {"width": float(size[0]), "depth": float(size[1]), "height": float(size[2]), "low": low.tolist(), "high": high.tolist()}


def main():
    args = sys.argv[sys.argv.index("--") + 1:]
    output_dir, target_square = os.path.abspath(args[0]), float(args[1])
    os.makedirs(output_dir, exist_ok=True)
    objects = bpy.data.objects

    pawns = [o for o in objects if o.name.startswith("pawn2")]
    xs = sorted(o.matrix_world.translation.x for o in pawns)
    source_square = (xs[-1] - xs[0]) / 7.0
    scale = target_square / source_square

    keep = set(TEMPLATE_SOURCES.values()) | {"board"}
    for obj in list(objects):
        if obj.name not in keep:
            bpy.data.objects.remove(obj, do_unlink=True)
    for name in TEMPLATE_SOURCES.values():
        apply_subdivision(objects[name], 1)

    transform = mathutils.Matrix.Rotation(math.pi, 4, "Z") @ mathutils.Matrix.Scale(scale, 4)
    for obj in list(objects):
        obj.parent = None
    for obj in list(objects):
        obj.matrix_world = transform @ obj.matrix_world

    # The board's inlaid letters and numbers face the other way from the pieces' layout: turn it so a1 is at
    # White's left.
    objects["board"].matrix_world = mathutils.Matrix.Rotation(math.pi, 4, "Z") @ objects["board"].matrix_world
    board_points = world_points(objects["board"])
    templates = {new: bake_to_origin(objects[source], new) for new, source in TEMPLATE_SOURCES.items()}
    for name in TEMPLATE_SOURCES:
        face_outward(objects[name])
        # The knight's flat sides meet at sharp edges; keep them crisp instead of a dark smudge where smooth
        # shading would blend across them. The turned pieces look best fully smooth.
        if name.endswith("knight"):
            soften_knight(objects[name], KNIGHT_STYLE)
    board = bake_to_origin(objects["board"], "board")
    align_board_grid(objects["board"], scale, target_square)
    points = np.array([tuple(v.co) for v in objects["board"].data.vertices])
    board["width"] = float(points[:, 0].max() - points[:, 0].min())
    for obj in objects:
        obj.data.materials.clear()

    usdz_path = os.path.join(output_dir, "WoodSet.usdz")
    bpy.ops.wm.usd_export(
        filepath=usdz_path, check_existing=False, export_materials=False, export_uvmaps=True, rename_uvmaps=True,
        export_normals=True, export_animation=False, export_lights=False, export_cameras=False,
        convert_orientation=True, export_global_forward_selection="NEGATIVE_Z", export_global_up_selection="Y",
        merge_parent_xform=True, root_prim_path="/ChessSet", convert_scene_units="METERS",
    )
    triangles = sum(sum(len(p.vertices) - 2 for p in objects[n].data.polygons) for n in TEMPLATE_SOURCES)
    metrics = {
        "source": "Classic wooden chess set by Numbian (Sketchfab), CC BY 4.0",
        "units": "meters, Y up, White on +Z, files a to h along +X",
        "scale": scale,
        "squareSize": target_square,
        "boardWidth": board["width"],
        "boardTop": board["height"],
        "templateTriangles": triangles,
        "pieceHeights": {name: size["height"] for name, size in templates.items()},
    }
    with open(os.path.join(output_dir, "wood_set_metrics.json"), "w") as handle:
        json.dump(metrics, handle, indent=2, sort_keys=True)
    print("METRICS", json.dumps(metrics, sort_keys=True))


main()
