"""Offline fault injection in private fixtures. No checkout or device writes."""
import hashlib
import json
from pathlib import Path
import runpy
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

g = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'release-runtime.py'))
pair = g['PAIR']
h = lambda b: hashlib.sha256(b).hexdigest()
summary = g['summary']


class ReleaseRuntime(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.spec = dict(schema=1, version='0.4.2', build=402,
                         previousLocalPair=dict(version='0.4.0', build=400),
                         previousAndroidHotfix=dict(version='0.4.1', build=401, apkSha256='a'*64),
                         runtimeLock='runtime-lock.json')
        self.write('android/release/pair.json', json.dumps(self.spec))
        self.write('android/app/build.gradle.kts', 'versionName = "0.4.2"\nversionCode = 402\n')
        self.write('android/macos_host/pubspec.yaml', 'version: 0.4.2+402\n')
        self.write('android/scripts/stage-android-cloud.py', 'stager')
        self.write('android/cloud/rules', 'rules')
        self.write('upstream/announcements/feed', 'feed')
        self.write('upstream/server/work.ts', 'source')
        self.write('scripts/patch.py', 'patch')
        payload = {'app/dist-server/work.js': h(b'work')}
        assets = {**summary(payload), 'totalBytes': 4}
        self.manifest = g['stamp'](self.spec, assets)
        self.write(g['ASSETS']/g['MANIFEST'], json.dumps(self.manifest))
        self.write(g['ASSETS']/'app/dist-server/work.js', 'work')
        self.write(g['STAGED']/'work.js', 'work')
        self.write(g['JNI']/'codec.so', 'codec')
        self.write(g['MAC']/'runtime/node','node')
        self.write(g['MAC']/'server/work.js', 'work')
        self.write('upstream/dist-server/work.js', 'work')
        self.write(g['MAC']/'companion/src/view.ts', 'view')
        applied = patch.dict(pair['fingerprint'].__globals__,
                             {'INPUTS': {'upstream': ('server',), 'scripts': ('.',)}})
        applied.start()
        self.addCleanup(applied.stop)
        source = pair['fingerprint'](self.root, ('upstream','scripts'))
        source.update(announcements=summary({'feed': h(b'feed')}), androidCloud=summary({'rules': h(b'rules')}),
                      cloudStager=h(b'stager'))
        server = summary({'work.js': h(b'work')})
        lock = dict(schema=1, source=source, reference=dict(androidApkSha256='a'*64),
                    android=dict(assets=assets, jni=summary({'codec.so':h(b'codec')}),
                                 server=server, aaptOmitted={}),
                    mac=dict(runtime=summary({'node':h(b'node')}),server=server,
                             companion=summary({'view.ts':h(b'view')})))
        self.write('android/release/runtime-lock.json',json.dumps(lock))

    def write(self, rel, value):
        f = self.root / rel
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(value)

    def test_verified_pair(self):
        self.assertEqual(g['check'](self.root)['build'], 402)

    def test_212_rejected(self):
        self.write(g['ASSETS']/g['MANIFEST'], json.dumps({**self.manifest,'versionCode':212}))
        with self.assertRaisesRegex(ValueError, 'stale'):
            g['check'](self.root, 'android')

    def test_relabelled_212_rejected_even_same_length(self):
        self.write(g['ASSETS']/'app/dist-server/work.js', 'OLD!')
        with self.assertRaisesRegex(ValueError, 'payload'):
            g['check'](self.root, 'android')

    def test_upstream_inputs_cannot_drift(self):
        for path in ['upstream/announcements/feed','upstream/server/work.ts','android/cloud/rules']:
            old = (self.root/path).read_text()
            with self.subTest(path=path):
                self.write(path,'new')
                with self.assertRaisesRegex(ValueError, 'source changed'):
                    g['check'](self.root)
                self.write(path,old)

    def test_staged_or_native_runtime_drift(self):
        for path in [g['STAGED']/'work.js', g['JNI']/'codec.so', g['MAC']/'runtime/node',
                     g['MAC']/'server/work.js','upstream/dist-server/work.js',
                     g['MAC']/'companion/src/view.ts']:
            old = (self.root/path).read_text()
            with self.subTest(path=path):
                self.write(path,'bad')
                with self.assertRaises(ValueError):
                    g['check'](self.root)
                self.write(path,old)

    def test_injected_file_or_symlink_rejected(self):
        f = self.root/g['ASSETS']/'unexpected'
        self.write(f.relative_to(self.root), 'old')
        with self.assertRaisesRegex(ValueError, 'payload'):
            g['check'](self.root, 'android')
        f.unlink()
        f.symlink_to(self.root/'upstream/server/work.ts')
        with self.assertRaisesRegex(ValueError,'linked'):
            g['check'](self.root, 'android')

    def test_only_known_internal_shim_is_accepted(self):
        folder = self.root/'harnesses'
        self.write('harnesses/package/run.js', 'ok')
        self.write('harnesses/package/alt.js', 'ok')
        shim = folder/'.bin/run'
        shim.parent.mkdir()
        allowed = {'.bin/run': '../package/run.js'}
        shim.symlink_to('../package/run.js')
        self.assertEqual(g['tree'](folder, allowed_links=allowed)['.bin/run'], h(b'ok'))
        shim.unlink()
        shim.symlink_to('../package/alt.js')
        with self.assertRaisesRegex(ValueError, 'linked'):
            g['tree'](folder, allowed_links=allowed)

    def test_verified_403_retains_older_hotfix_and_advances_both_floors(self):
        target = {**self.spec, 'version': '0.4.3', 'build': 403,
                  'previousLocalPair': {'version': '0.4.2', 'build': 402}}
        self.write('android/release/pair.json', json.dumps(target))
        self.write('android/app/build.gradle.kts', 'versionName = "0.4.3"\nversionCode = 403\n')
        self.write('android/macos_host/pubspec.yaml', 'version: 0.4.3+403\n')
        self.write(g['ASSETS']/g['MANIFEST'],
                   json.dumps({**self.manifest, 'versionName': '0.4.3', 'versionCode': 403}))
        self.assertEqual(g['check'](self.root)['build'], 403)
        for key, version, build in [('previousLocalPair', '0.4.3', 403),
                                    ('previousAndroidHotfix', '0.4.3', 403),
                                    ('previousAndroidHotfix', '0.4.1', 402)]:
            bad = {**target, key: {**target[key], 'version': version, 'build': build}}
            with self.subTest(key=key, version=version, build=build):
                self.write('android/release/pair.json', json.dumps(bad))
                with self.assertRaisesRegex(ValueError, 'advance'):
                    g['check'](self.root)

    def test_503_relay_overlay_is_narrow_and_content_pinned(self):
        names = (
            'src/control.ts', 'src/devices.ts', 'src/index.ts', 'src/proxy.ts',
            'src/phone-relay.ts', 'src/phone-workspace-snapshot.ts',
            'test/pairing-feedback.test.ts', 'test/phone-delegation.test.ts',
            'test/phone-relay.test.ts', 'test/phone-workspace-snapshot.test.ts',
            'test/phone-long-poll.test.ts',
        )
        records = {}
        for name in names:
            rel = 'upstream/companion/' + name
            self.write(rel, name)
            records[rel] = {'before': None, 'after': h(name.encode())}
        filename = 'companion-overlay-503.json'
        rel = 'android/release/' + filename
        self.write(rel, json.dumps(records))
        spec = {'build': 503, 'companionOverlay': filename}
        next_name = 'companion-overlay-504.json'
        self.write('android/release/' + next_name, json.dumps(records))
        next_spec = {'build': 504, 'companionOverlay': next_name}
        latest_name = 'companion-overlay-505.json'
        self.write('android/release/' + latest_name, json.dumps(records))
        latest_spec = {'build': 505, 'companionOverlay': latest_name}
        for valid in (spec, next_spec, latest_spec):
            self.assertEqual(g['overlay'](self.root, valid), records)
        for invalid in ({**next_spec, 'companionOverlay': filename},
                        {**spec, 'companionOverlay': next_name},
                        {**latest_spec, 'companionOverlay': next_name},
                        {**next_spec, 'companionOverlay': latest_name}):
            with self.assertRaisesRegex(ValueError, 'unrecognised candidate'):
                g['overlay'](self.root, invalid)
        with self.assertRaisesRegex(ValueError, 'unrecognised candidate'):
            g['overlay'](self.root, {**spec, 'build': 502})
        with self.assertRaisesRegex(ValueError, 'unrecognised candidate'):
            g['overlay'](self.root, {**latest_spec, 'build': 506})
        foreign = 'upstream/companion/src/pairing-core.ts'
        self.write(foreign, 'not approved')
        self.write(rel, json.dumps({**records, foreign: {'before': None, 'after': h(b'not approved')}}))
        with self.assertRaisesRegex(ValueError, 'outside approved'):
            g['overlay'](self.root, spec)
        self.write(rel, json.dumps(records))
        self.write('upstream/companion/src/phone-relay.ts', 'changed')
        with self.assertRaisesRegex(ValueError, 'source drift'):
            g['overlay'](self.root, spec)

    def test_401_hotfix_floor(self):
        self.write('android/release/pair.json', json.dumps({**self.spec,'build':401}))
        with self.assertRaisesRegex(ValueError, 'hotfix'):
            g['check'](self.root)


if __name__ == '__main__':
    unittest.main(verbosity=2)
