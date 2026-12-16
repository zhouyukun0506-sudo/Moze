#!/usr/bin/env python3
"""Build a private Mac runtime review tree from independently reproduced public inputs."""
import argparse
import hashlib
import json
import runpy
import shutil
import tarfile
from pathlib import Path

URL = "https://nodejs.org/dist/v26.4.0/node-v26.4.0-darwin-arm64.tar.xz"
NODE_SHA256 = "bef4c7e75087c029835f519a7ba640eba52fa617fadb3a9049828ff3b45b57dd"
ROOT = Path(__file__).resolve().parents[1]
guard=runpy.run_path(str(ROOT/"android/scripts/community-runtime.py"))
def real(raw):
    supplied=raw.expanduser()
    if supplied.is_symlink(): raise ValueError("linked source input")
    return supplied.resolve(strict=True)

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--node-tar",required=True,type=Path)
    p.add_argument("--backend-a",required=True,type=Path)
    p.add_argument("--backend-b",required=True,type=Path)
    p.add_argument("--companion-src",required=True,type=Path)
    p.add_argument("--out",required=True,type=Path)
    a=p.parse_args()
    node, first, second, companion=map(real,(a.node_tar,a.backend_a,a.backend_b,a.companion_src))
    out=a.out.expanduser()
    out=out.parent.resolve(strict=True)/out.name
    assert not out.is_relative_to(ROOT), "a staging area is required outside the source checkout"
    assert first!=second and not first.is_relative_to(second) and not second.is_relative_to(first)
    sha=hashlib.sha256()
    with node.open("rb") as f:
        for chunk in iter(lambda: f.read(1024**2),b""): sha.update(chunk)
    assert sha.hexdigest()==NODE_SHA256, "official Node tar SHA-256 mismatch"
    index=guard["path_summary"](first, allow_source_metadata=True)
    assert index==guard["path_summary"](second, allow_source_metadata=True) and "index.js" in index, "independent server builds differ"
    items=guard["path_summary"](companion, allow_source_metadata=True)
    assert "index.ts" in items and "proxy.ts" in items, "incomplete companion source"
    out.mkdir(mode=0o700)
    runtime=out/"Resources/runtime";runtime.mkdir(parents=True,mode=0o700)
    with tarfile.open(node,"r:xz") as tar:
        for member,dst in [
            ("node-v26.4.0-darwin-arm64/bin/node",runtime/"node"),
            ("node-v26.4.0-darwin-arm64/LICENSE",runtime/"LICENSE"),
        ]:
            info=tar.getmember(member)
            assert info.isfile() and 0<info.size<200_000_000
            with tar.extractfile(info) as inp,dst.open("xb") as f: shutil.copyfileobj(inp,f)
            if dst.name=="node": dst.chmod(0o700)
    for base,rows,to in [(first,index,out/"Resources/server"),(companion,items,out/"Resources/companion/src")]:
        for name in rows:
            dest=to/name; dest.parent.mkdir(parents=True,exist_ok=True)
            with (base/name).open("rb") as inp, dest.open("xb") as f: shutil.copyfileobj(inp,f)
        assert guard["path_summary"](to)==rows, "staged input differs"
    guard["directory_exclusion"](out/"Resources")
    evidence={
        "profile":"community-byo","publish":False,"finalReleaseLock":False,
        "nodeSource":URL,"nodeTarSha256":NODE_SHA256,"server":guard["summary"](index),
        "companionSource":guard["summary"](items),"runtime":guard["summary"](guard["path_summary"](runtime)),
    }
    (out/"mac-input-receipt.private.json").write_text(json.dumps(evidence,indent=2)+"\n")
    print(json.dumps(evidence,sort_keys=True))

if __name__=="__main__":
    main()
