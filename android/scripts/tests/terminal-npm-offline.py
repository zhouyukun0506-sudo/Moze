#!/usr/bin/env python3
"""Offline Unix-host npm smoke. Only fixtures; never uses a personal npmrc/prefix."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time


def main():
    node = Path(shutil.which("node")).resolve()
    with tempfile.TemporaryDirectory(prefix="moze-npm-fixture-") as scratch:
        root = Path(scratch).resolve()
        project = root / "project"
        home = root / "home"
        prefix = home / ".moze-npm"
        for p in [project, prefix, root / "cache", root / "temp"]:
            p.mkdir(parents=True)
        env = dict(
            HOME=str(home), PATH=f"{node.parent}:/usr/bin:/bin",
            TMPDIR=str(root / "temp"), npm_config_prefix=str(prefix),
            npm_config_cache=str(root / "cache"),
            npm_config_userconfig=str(home / ".npmrc"),
            npm_config_globalconfig=str(root / "config"),
            npm_config_registry="http://127.0.0.1:1/",
            npm_config_offline="true", npm_config_audit="false",
            npm_config_fund="false", npm_config_update_notifier="false",
        )
        def run(*args, cwd=project, ok=True):
            result = subprocess.run(args, env=env, cwd=cwd, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, text=True, timeout=25)
            if (result.returncode == 0) != ok:
                raise AssertionError((args[:2], result.returncode, result.stderr[:500]))
            return result.stdout.strip()
        print("Host-only:", run("node", "--version"), "npm", run("npm", "--version"),
              "npx", run("npx", "--version"))
        def package(version, install=None):
            src = root / ("src" + version)
            src.mkdir()
            data = dict(name="moze-echo-fixture", version=version,
                        bin={"moze-echo-fixture":"cli.js"})
            if install:
                data["scripts"] = {"install":install}
            (src / "package.json").write_text(json.dumps(data))
            (src / "cli.js").write_text('#!/usr/bin/env node\nconsole.log("fixture ' + version + '")\n')
            result = json.loads(run("npm", "pack", "--ignore-scripts", "--json", cwd=src))
            return str(src / result[0]["filename"])
        v1, v2 = package("1.0.0"), package("2.0.0")
        (project / "package.json").write_text(json.dumps(dict(
            name="terminal-test", version="0.0.0", private=True, scripts={"smoke":"moze-echo-fixture"})))
        run("npm", "install", v1)
        assert (project / "package-lock.json").is_file()
        run("npm", "ci")
        assert run("npm", "run", "--silent", "smoke") == "fixture 1.0.0"
        assert run("npx", "--offline", "--no", "moze-echo-fixture") == "fixture 1.0.0"
        print("PASS npm install, npm ci, npm run, npx --offline --no")
        run("npm", "install", "-g", v1)
        command = str(prefix / "bin" / "moze-echo-fixture")
        assert run(command) == "fixture 1.0.0"
        run("npm", "install", "-g", v2)
        assert run(command) == "fixture 2.0.0"
        assert run("npx", "--offline", "--no", "moze-echo-fixture") == "fixture 1.0.0"
        run("npm", "uninstall", "-g", "moze-echo-fixture")
        assert not Path(command).exists()
        run("npm", "uninstall", "moze-echo-fixture")
        assert not (project / "node_modules/moze-echo-fixture").exists()
        print("PASS isolated global 1.0.0 to 2.0.0, project pinned, both removed")
        broken = package("3.0.0", 'node -e "process.exit(9)"')
        run("npm", "install", broken, ok=False)
        assert not (project / "node_modules/moze-echo-fixture").exists()
        print("PASS rejected package install did not report success")
        wait = package("4.0.0", 'node -e "require(\'fs\').writeFileSync(process.env.HOME+\'/started\',\'ok\');setTimeout(()=>{},30000)"')
        child = subprocess.Popen(["npm","install",wait], cwd=project, env=env, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, start_new_session=True)
        try:
            for _ in range(150):
                if (home / "started").exists():
                    break
                time.sleep(.05)
            assert (home / "started").exists()
            os.killpg(child.pid, signal.SIGINT)
            child.communicate(timeout=8)
            assert child.returncode != 0
            print("PASS in-flight synthetic install cancelled; exit", child.returncode)
        finally:
            if child.poll() is None:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()

if __name__ == "__main__":
    main()
