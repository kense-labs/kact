"""Check the live console descriptor, native accessibility trees and framebuffer."""
import json
from pathlib import Path
import struct
import subprocess
import sys
import urllib.request


def check(binary, port, directory):
    http = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    for path, mode in (("/", "overview"), ("/ui", "overview"), ("/build", "overview"),
                       ("/dev", "dev"), ("/diff", "changes")):
        with http.open(f"http://127.0.0.1:{port}{path}", timeout=10) as response:
            meta = json.load(response)
        assert meta["engine"] == "kgpui" and meta["web"] is False, meta
        assert meta["mode"] == mode and meta["views"] == 14, meta
    seen = set()
    for view in "overview projects workflows builds detail runners vms envs artifacts releases cache settings dev changes".split():
        tree = json.loads(subprocess.check_output([binary, "ui-tree", "--view", view], timeout=90))
        nodes = tree["nodes"]
        assert tree["node_count"] == len(nodes) >= 10 and nodes[0]["role"] == "Window", view
        names = tuple(n["name"] for n in nodes)
        assert names not in seen, f"{view} rendered a duplicate view"
        seen.add(names)
        if view == "overview":
            assert "6-Arch Target Readiness" in names, names
            for target in ("Native", "Cross Compile", "KVMM HVF", "KVMM Prism", "KVMM / Knix", "KVMM TSO"):
                assert "• " + target in names, target
    output = Path(directory) / "overview.png"
    result = subprocess.check_output([binary, "snap", "--view", "overview", "--out", output,
                                      "--width", "1440", "--height", "900"], timeout=90)
    image = output.read_bytes()
    assert json.loads(result)["ok"] is True and image.startswith(b"\x89PNG\r\n\x1a\n")
    assert len(image) > 10000 and struct.unpack(">II", image[16:24]) == (1440, 900)


if __name__ == "__main__":
    check(*sys.argv[1:])
