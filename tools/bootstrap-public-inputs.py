#!/usr/bin/env python3
"""Verify selected public assets. --fetch can restore only missing exact inputs."""
import argparse, hashlib, json, os, re, stat, sys
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import build_opener, HTTPRedirectHandler, ProxyHandler, Request

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise RuntimeError("redirect prohibited for pinned inputs")

ap = argparse.ArgumentParser(description=__doc__)
ap.add_argument("--fetch", action="store_true")
args = ap.parse_args()
root = Path(__file__).resolve().parents[1]
src = root / "tools/public-inputs.lock.json"
opener = build_opener(ProxyHandler({}), NoRedirect)
seen = set()
missing = 0
for x in json.loads(src.read_text()):
    name = x["path"]
    rel = Path(name)
    parts = rel.parts
    assert parts and not rel.is_absolute() and not set(parts) & {".", "..", ".git"} and "\\" not in name
    assert name not in seen
    seen.add(name)
    f = root / rel
    assert f.resolve() == f
    u = urlsplit(x["url"])
    assert u.scheme == "https" and u.hostname == "raw.githubusercontent.com" and u.port is None and u.username is None and not u.query and not u.fragment
    size = x["bytes"]
    assert type(size) is int and 0<size<=20*1024**2 and re.fullmatch("[a-f0-9]{64}", x["sha256"])
    if os.path.lexists(f):
        assert f.is_file() and not f.is_symlink() and f.stat().st_size==size
        data = f.read_bytes()
    elif args.fetch:
        with opener.open(Request(x["url"],headers={"User-Agent":"Moze-public-inputs/1"}),timeout=30) as stream:
            data = stream.read(size+1)
        assert len(data)==size and hashlib.sha256(data).hexdigest()==x["sha256"], "download fails validation: "+name
        f.parent.mkdir(parents=True,exist_ok=True)
        with f.open("xb") as out: out.write(data)
    else:
        print("MISSING", name)
        missing += 1
        continue
    assert len(data)==size and hashlib.sha256(data).hexdigest()==x["sha256"], "mismatch: "+name
    print("OK", name)
sys.exit(1 if missing else 0)
