#!/usr/bin/env python3
"""Read-only Release gate. Check actual contents, not mtimes or a claimed version."""
import hashlib
import json
import os
from pathlib import Path
import runpy
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[2]
PAIR = runpy.run_path(str(Path(__file__).with_name('paired-release.py')))
require = PAIR['require']
digest = PAIR['VERIFY']['file_digest']
stream_digest = PAIR['VERIFY']['digest']
ASSETS = Path('android/app/src/main/assets')
MAC = Path('android/macos_host/macos/Runner/Resources')
MANIFEST = 'asset-manifest.json'
STAGED = Path('staged/assets/app/dist-server')
JNI = Path('android/app/src/main/jniLibs/arm64-v8a')


def summary(mapping):
    encoded = json.dumps(mapping, sort_keys=True).encode()
    return {'files': len(mapping), 'sha256': hashlib.sha256(encoded).hexdigest()}


def tree(folder, *, allowed_links=None):
    require(folder.is_dir() and not folder.is_symlink(), 'missing / linked directory: ' + str(folder))
    files = {}
    for base, dirs, names in os.walk(folder, onerror=lambda error: require(False, str(error))):
        for item in dirs + names:
            path = Path(base, item)
            if path.is_symlink():
                # npm shims in the original asset mirror: pin both the relative target and
                # the resulting bytes. Reject directory links, chains and external paths.
                target = (allowed_links or {}).get(path.relative_to(folder).as_posix())
                require(target and os.readlink(path) == target and item not in dirs and
                        path.resolve().is_relative_to(folder.resolve()) and
                        path.resolve() == Path(os.path.abspath(path.parent.resolve()/target)),
                        'linked runtime input: ' + str(path))
        for name in names:
            if name == '.DS_Store' or name.startswith('._'):
                continue
            path = Path(base, name)
            require(path.is_file(), 'non-regular runtime input: ' + str(path))
            files[path.relative_to(folder).as_posix()] = digest(path)
    return files


def overlay(root, spec):
    if not spec.get('companionOverlay'):
        return {}
    allowed = {
        "upstream/companion/src/control.ts",
        "upstream/companion/src/index.ts",
        "upstream/companion/src/proxy.ts",
        "upstream/companion/src/phone-workspace-snapshot.ts",
        "upstream/companion/src/phone-relay.ts",
        "upstream/companion/test/phone-relay.test.ts",
        "upstream/companion/test/phone-workspace-snapshot.test.ts",
    }
    v = spec['build']
    require(v in (500, 501, 502, 503, 504) and
            spec['companionOverlay'] == f'companion-overlay-{v if v >= 503 else min(v, 501)}.json',
            'unrecognised candidate Companion overlay')
    if v >= 501:
        allowed.update({
            "upstream/companion/src/devices.ts",
            "upstream/companion/test/pairing-feedback.test.ts",
            "upstream/companion/test/phone-delegation.test.ts",
        })
    if v in (503, 504):
        allowed.add('upstream/companion/test/phone-long-poll.test.ts')
    records = json.loads((root/'android/release'/spec['companionOverlay']).read_text())
    require(set(records) == allowed, 'outside approved Companion delta')
    for path, row in records.items():
        file = root/path
        require(file.is_file() and not file.is_symlink() and file.resolve().is_relative_to(root.resolve())
                and digest(file) == row['after'], 'Companion overlay source drift: ' + path)
    return records


def check_companion(root, spec, files, expected):
    files = dict(files)
    for path, row in overlay(root, spec).items():
        if not path.startswith('upstream/companion/src/'):
            continue
        rel = path.removeprefix('upstream/companion/src/')
        require(files.pop(rel, None) == row['after'], 'Companion overlay binary drift: ' + rel)
        if row['before'] is not None:
            files[rel] = row['before']
    require(summary(files) == expected, 'locked 409 Companion baseline drift')
    return True


def source_lock(root, lock):
    records = overlay(root, PAIR['pair'](root))
    source = PAIR['fingerprint'](root, ('upstream', 'scripts'),
                                pinned_originals={p:r['before'] for p,r in records.items()})
    source.update(announcements=summary(tree(root/'upstream/announcements')),
                  androidCloud=summary(tree(root/'android/cloud')),
                  cloudStager=digest(root/'android/scripts/stage-android-cloud.py'))
    require(source == lock['source'], 'runtime source changed; recompile and independently review new hashes')


def stamp(spec, assets):
    return {'versionCode': spec['build'], 'versionName': spec['version'], 'abi': 'arm64-v8a',
            'assetHash': assets['sha256'], 'fileCount': assets['files'], 'totalBytes': assets['totalBytes']}


def assert_assets(spec, expected, manifest, mapping, size):
    require(manifest == stamp(spec, expected), 'asset-manifest.json is stale or not content-addressed')
    require({**summary(mapping), 'totalBytes': size} == expected, 'Android payload differs from pinned bytes')


def check(root, platform='both'):
    spec = PAIR['pair'](root)
    require(spec.get('runtimeLock') == 'runtime-lock.json', 'missing release runtime lock')
    lock = json.loads((root/'android/release/runtime-lock.json').read_text())
    require(lock['schema'] == 1 and lock['reference']['androidApkSha256'] ==
            spec['previousAndroidHotfix']['apkSha256'], 'unrecognised release runtime provenance')
    source_lock(root, lock)
    if platform in ('android', 'both'):
        a = lock['android']
        base = root/ASSETS
        manifest = json.loads((base/MANIFEST).read_text())
        require(manifest == stamp(spec, a['assets']), 'asset-manifest.json is stale or not content-addressed')
        files = tree(base, allowed_links=a.get("assetLinks"))
        files.pop(MANIFEST)
        # AAPT omits precisely these four package metadata files. Accept only their recorded bytes.
        for key, sha in a['aaptOmitted'].items():
            require(files.pop(key, sha) == sha, 'unexpected AAPT metadata: ' + key)
        assert_assets(spec, a['assets'], manifest, files, sum((base/key).stat().st_size for key in files))
        require(summary(tree(root/JNI)) == a['jni'], 'Android native libraries changed')
        require(summary(tree(root/STAGED)) == a['server'], 'staged Android runtime drift')
    if platform in ('mac', 'both'):
        for prefix, key in [(MAC/'server', 'server'), (Path('upstream/dist-server'), 'server'),
                            (MAC/'companion/src', 'companion'), (MAC/'runtime', 'runtime')]:
            if key == 'companion':
                check_companion(root, spec, tree(root/prefix), lock['mac'][key])
            else:
                require(summary(tree(root/prefix)) == lock['mac'][key], 'macOS runtime drift: ' + str(prefix))
    return {'version': spec['version'], 'build': spec['build'], 'contentVerified': platform}


def archived(z, prefix, omitted=(), *, apple=False):
    files, total = {}, 0
    for item in z.infolist():
        name = item.filename
        if not name.startswith(prefix) or item.is_dir():
            continue
        key = name[len(prefix):]
        if key.startswith(omitted) or (apple and Path(key).name.startswith(('._', '.DS_Store'))):
            continue
        require(key not in files, 'duplicate archive member')
        with z.open(item) as stream:
            files[key] = stream_digest(stream)
        total += item.file_size
    return files, total


def artifacts(root, directory, spec):
    lock = json.loads((root/'android/release/runtime-lock.json').read_text())
    a = lock['android']
    base = 'Moze-' + spec['version']
    with zipfile.ZipFile(directory/(base+'-Android-arm64.apk')) as z:
        manifest = json.loads(z.read('assets/'+MANIFEST))
        hashes, size = archived(z, 'assets/', ('dexopt/', 'flutter_assets/', 'mlkit_barcode_models/'))
        hashes.pop(MANIFEST)
        assert_assets(spec, a['assets'], manifest, hashes, size-z.getinfo('assets/'+MANIFEST).file_size)
        native = {}
        for name in a['jniNames']:
            with z.open('lib/arm64-v8a/'+name) as stream:
                native[name] = stream_digest(stream)
        require(summary(native) == a['jni'], 'packaged native Android runtime drift')
    with zipfile.ZipFile(directory/(base+'-macOS-arm64.zip')) as z:
        for path, key in [('server/', 'server'), ('companion/src/', 'companion')]:
            values, _ = archived(z, 'Moze.app/Contents/Resources/'+path, apple=True)
            if key == 'companion':
                check_companion(root, spec, values, lock['mac'][key])
            else:
                require(summary(values) == lock['mac'][key], 'packaged Mac runtime drift: ' + path)
    return {'androidAssets': a['assets'], 'androidJni': a['jni'], 'macServer': lock['mac']['server'],
            'macCompanionBaseline': lock['mac']['companion'], 'macCompanion': summary(values), 'macNativeInputs': lock['mac']['runtime']}


if __name__ == '__main__':
    if len(sys.argv) not in (2, 4) or sys.argv[1] not in ('android', 'mac', 'both'):
        sys.exit('usage: release-runtime.py android|mac|both [--profile daily|community-byo]')
    profile = 'community-byo'
    if len(sys.argv) == 4:
        require(sys.argv[2] == '--profile', 'invalid release flag')
        profile = sys.argv[3]
    try:
        require(profile in ('daily', 'community-byo'), 'invalid release profile')
        if profile == 'community-byo':
            checker = runpy.run_path(str(Path(__file__).with_name('community-runtime.py')))
            print(json.dumps(checker['check'](ROOT, sys.argv[1]), sort_keys=True))
        else:
            print(json.dumps(check(ROOT, sys.argv[1]), sort_keys=True))
    except (ValueError, OSError, KeyError, TypeError) as error:
        if profile == 'community-byo':
            sys.exit(f'Community Release blocked: {error}. Keep the Community input lock separate from daily.')
        sys.exit(f'Release blocked: {error}. Use bash android/scripts/build-local-pair.sh --fresh '
                 '/path/to/NEW-empty-build from the project root; never relabel an old asset manifest.')
