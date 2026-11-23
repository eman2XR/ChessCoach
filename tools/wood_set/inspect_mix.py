"""Prints the unlinked inputs of Mix and Mapping nodes."""
import bpy

for mat in bpy.data.materials:
    if not mat.use_nodes:
        continue
    for node in mat.node_tree.nodes:
        if node.type in ("MIX", "MAPPING"):
            values = []
            for socket in node.inputs:
                if socket.enabled and not socket.is_linked and hasattr(socket, "default_value"):
                    v = socket.default_value
                    values.append(f"{socket.name}={tuple(round(x, 4) for x in v) if hasattr(v, '__len__') else round(v, 4)}")
            print(f"{mat.name} {node.type} {node.name}: {values}")
