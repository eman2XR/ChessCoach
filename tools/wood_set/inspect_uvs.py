"""Prints the UV range of each piece mesh and the board, to see which part of the photo texture they sample."""
import bpy

for name in ["board", "king", "king2", "pawn", "pawn2", "knight", "knight2", "tower", "tower2", "rook", "rook2", "queen", "queen2"]:
    obj = bpy.data.objects[name]
    uv = obj.data.uv_layers.active.data
    us = [d.uv[0] for d in uv]
    vs = [d.uv[1] for d in uv]
    print(f"UV {name}: u {min(us):.3f}..{max(us):.3f} v {min(vs):.3f}..{max(vs):.3f}")
