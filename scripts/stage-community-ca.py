"""Stage the pinned public trust bundle; never accept a mismatched existing file."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def keep_exact(path, expected):
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        raise ValueError(f"refusing linked Community trust input: {path.name}")
    try:
        with path.open("xb") as f:
            f.write(expected)
    except FileExistsError:
        if not path.is_file() or path.read_bytes() != expected:
            raise ValueError(f"stale Community trust input: {path.name}; use a fresh staging directory")


def stage(dest, pem_file):
    lock = json.loads((ROOT / "tools/runtime-locks/android-ca.json").read_text())
    license_bytes = (ROOT / "docs/licenses/MPL-2.0.txt").read_bytes()
    if sha(license_bytes) != lock["licenseSha256"]:
        raise ValueError("Mozilla MPL-2.0 text digest mismatch")
    with tempfile.TemporaryDirectory(prefix="moze-ca-") as tmp:
        if not pem_file:
            pem_file = Path(tmp) / "cacert.pem"
            subprocess.run(["curl", "--disable", "-fsSL", "--proto", "=https", "--proto-redir",
                            "=https", "--retry", "3", "--max-time", "120",
                            lock["url"], "-o", str(pem_file)], check=True)
        pem = pem_file.read_bytes()
        if sha(pem) != lock["sha256"] or pem.count(b"-----BEGIN CERTIFICATE-----") != lock["certificates"]:
            raise ValueError("Community CA data does not match the official dated checksum")
        if b"-----BEGIN PRIVATE KEY-----" in pem:
            raise ValueError("key material cannot be inside the certificate bundle")
    keep_exact(dest / "cacert.pem", pem)
    keep_exact(dest / "app/licenses/cacert-MPL-2.0.txt", license_bytes)
    keep_exact(dest / "app/licenses/cacert-source.json",
               (ROOT / "tools/runtime-locks/android-ca.json").read_bytes())
    return lock["sha256"]


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--dest", required=True, type=Path)
    cli.add_argument("--pem", type=Path, help="optional local archived PEM; verified identically")
    options = cli.parse_args()
    try:
        print(stage(options.dest.resolve(), options.pem))
    except (OSError, ValueError, subprocess.SubprocessError) as err:
        cli.exit(1, f"Community CA staging blocked: {err}\n")
