"""Prints each material's node links and image files, and each mesh's modifiers and UV layers."""
import bpy

for mat in bpy.data.materials:
    if not mat.use_nodes:
        continue
    print(f"MAT {mat.name}")
    for node in mat.node_tree.nodes:
        extra = ""
        if node.type == "TEX_IMAGE" and node.image:
            extra = f" image={node.image.filepath} cs={node.image.colorspace_settings.name}"
        if node.type == "MIX":
            extra = f" blend={node.blend_type} data={node.data_type}"
        if node.type == "BSDF_PRINCIPLED":
            extra = " " + ", ".join(f"{i.name}={tuple(round(x, 3) for x in i.default_value) if hasattr(i.default_value, '__len__') else round(i.default_value, 3)}"
                                    for i in node.inputs if not i.is_linked and i.name in ("Base Color", "Roughness", "Metallic", "Specular IOR Level", "Coat Weight", "IOR"))
        if node.type == "VALTORGB":
            extra = " stops=" + str([(round(e.position, 3), tuple(round(c, 3) for c in e.color)) for e in node.color_ramp.elements])
        if node.type == "MATH":
            extra = f" op={node.operation} value={[round(i.default_value, 3) for i in node.inputs if not i.is_linked]}"
        print(f"  NODE {node.name} {node.type}{extra}")
    for link in mat.node_tree.links:
        print(f"  LINK {link.from_node.name}.{link.from_socket.name} -> {link.to_node.name}.{link.to_socket.name}")
seen = set()
for obj in bpy.data.objects:
    if obj.type == "MESH" and obj.data.name not in seen:
        seen.add(obj.data.name)
        print(f"MESH {obj.name} data={obj.data.name} mods={[(m.type, getattr(m, 'levels', None), getattr(m, 'render_levels', None)) for m in obj.modifiers]} uvs={[u.name for u in obj.data.uv_layers]}")
