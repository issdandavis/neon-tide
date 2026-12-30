"""Prints the node tree, material names and bounds of GLB files (no dependencies).

    python tools/glb_info.py assets/models/landmarks/*.glb
"""
import json
import struct
import sys


def load(path):
    with open(path, "rb") as f:
        data = f.read()
    magic, version, length = struct.unpack_from("<III", data, 0)
    assert magic == 0x46546C67, path
    clen, ctype = struct.unpack_from("<II", data, 12)
    return json.loads(data[20:20 + clen].decode("utf8"))


def main():
    for path in sys.argv[1:]:
        g = load(path)
        acc = g.get("accessors", [])
        mats = [m.get("name", "?") for m in g.get("materials", [])]
        print("== %s  nodes=%d meshes=%d materials=%s" % (path.split("/")[-1], len(g.get("nodes", [])), len(g.get("meshes", [])), mats))
        for i, n in enumerate(g.get("nodes", [])):
            line = "  node %-18s" % n.get("name", i)
            if "translation" in n:
                line += " t=(%.2f, %.2f, %.2f)" % tuple(n["translation"])
            if "rotation" in n:
                line += " r=(%.2f, %.2f, %.2f, %.2f)" % tuple(n["rotation"])
            if "mesh" in n:
                lo = [1e9] * 3
                hi = [-1e9] * 3
                tris = 0
                names = []
                for p in g["meshes"][n["mesh"]]["primitives"]:
                    a = acc[p["attributes"]["POSITION"]]
                    for k in range(3):
                        lo[k] = min(lo[k], a["min"][k])
                        hi[k] = max(hi[k], a["max"][k])
                    tris += acc[p["indices"]]["count"] // 3 if "indices" in p else a["count"] // 3
                    names.append(mats[p["material"]] if "material" in p else "-")
                line += " tris=%d box=(%.1f..%.1f, %.1f..%.1f, %.1f..%.1f) %s" % (tris, lo[0], hi[0], lo[1], hi[1], lo[2], hi[2], ",".join(names))
            if "children" in n:
                line += " children=%s" % n["children"]
            print(line)


if __name__ == "__main__":
    main()
