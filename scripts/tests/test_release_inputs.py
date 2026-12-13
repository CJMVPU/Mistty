"""Exercise stale core and release mismatch rejection without building the app."""
import hashlib
import json
import importlib.util
import io
from pathlib import Path
import plistlib
import re
import shutil
import tarfile
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts' / f'{name}.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class NativeInputTests(unittest.TestCase):
    def test_rejects_stale_recipe_and_changed_or_missing_outputs(self):
        module = load('native_inputs')
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            recipe = dict(version='1.2.3', optimize='Debug', sdk='new', docs=False, sources='abc')
            for name in ('lib/libpcre2-wuffs.a', 'native/TerminalUnicode.bin', 'native/Wuffs/wuffs.h',
                         'native/App/CommandCatalog.swift', 'native/Fonts/face.ttf', 'share/mistty/settings-catalog.json'):
                path = out / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(name)
            self.assertFalse(module.current(out, recipe))
            stamp = out / '.manifest'
            stamp.write_text(json.dumps(dict(inputs=recipe, outputs=module.fingerprint(out, out.rglob('*')))))
            self.assertTrue(module.current(out, recipe))
            for key in recipe:
                self.assertFalse(module.current(out, dict(recipe, **{key: 'stale'})))
            for path in list(out.rglob('*')):
                if path.is_file() and path != stamp:
                    data = path.read_bytes()
                    path.unlink()
                    self.assertFalse(module.current(out, recipe))
                    path.write_text('stale')
                    self.assertFalse(module.current(out, recipe))
                    path.write_bytes(data)
            self.assertTrue(module.current(out, recipe))
            (out / 'unexpected').touch()
            self.assertFalse(module.current(out, recipe))

    def test_rejects_corrupt_cache_and_bad_download(self):
        module = load('native_inputs')
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            work = root / 'work'
            work.mkdir()
            digest = hashlib.sha256(b'expected').hexdigest()
            pin = dict(sha256=digest, url='https://example.invalid/source')
            archive = root / (digest + '.tar.gz')
            archive.write_bytes(b'corrupt')
            def download(command, **kwargs):
                command[command.index('-o') + 1].write_bytes(b'invalid')
            with patch.object(module, 'CACHE', root), patch.object(module.subprocess, 'run', side_effect=download) as run:
                with self.assertRaisesRegex(ValueError, 'SHA-256 mismatch'):
                    module.fetch(pin, work)
                archive.write_bytes(b'expected')
                self.assertEqual(module.fetch(pin, work), archive)
                run.assert_called_once()

    def test_cannot_extract_outside_the_package(self):
        module = load('native_inputs')
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            archive = work / 'example.tar.gz'
            with tarfile.open(archive, 'w:gz') as package:
                member = tarfile.TarInfo('themes/../escape')
                member.size = 1
                package.addfile(member, io.BytesIO(b'x'))
            with patch.object(module, 'fetch', return_value=archive), self.assertRaises(ValueError):
                module.unpack('themes', dict(directory='themes'), work)
            self.assertFalse((work / 'escape').exists())

    def test_catalog_matches_swift_definitions(self):
        load('native_inputs').validate_catalog()


class ReleaseVersionTests(unittest.TestCase):
    def test_sync_targets_and_reject_stale_notes_tag_and_bundle(self):
        module = load('check-versions')
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ('VERSION', 'RELEASE_NOTES.md', 'macos/Ghostty.xcodeproj/project.pbxproj'):
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / name, path)
            with patch.object(module, 'ROOT', root):
                version, number = module.check_app_version()
                marketing = re.split(r'[-+]', version)[0]
                module.check_app_version(tag=f'v{version}')
                with self.assertRaises(ValueError):
                    module.check_app_version(tag='v99.99.99')
                project = root / 'macos/Ghostty.xcodeproj/project.pbxproj'
                original = project.read_text()
                project.write_text(original.replace(f'MARKETING_VERSION = {marketing};', 'MARKETING_VERSION = 99.99.99;'))
                with self.assertRaises(ValueError):
                    module.check_app_version()
                module.check_app_version(sync=True)
                self.assertEqual(project.read_text(), original)
                module.check_app_version(sync=True, build_number=int(number) + 1)
                self.assertEqual(module.check_app_version()[1], str(int(number) + 1))
                self.assertEqual(project.read_text().count('CURRENT_PROJECT_VERSION = 1;'), original.count('CURRENT_PROJECT_VERSION = 1;'))
                bundle = root / 'test.app'
                (bundle / 'Contents').mkdir(parents=True)
                info = {'MisttyVersion': version, 'CFBundleShortVersionString': marketing, 'CFBundleVersion': str(int(number) + 1)}
                path = bundle / 'Contents/Info.plist'
                path.write_bytes(plistlib.dumps(info))
                module.check_app_version(app=bundle)
                info['MisttyVersion'] = '99.99.99'
                path.write_bytes(plistlib.dumps(info))
                with self.assertRaises(ValueError):
                    module.check_app_version(app=bundle)
                (root / 'RELEASE_NOTES.md').write_text('# Mistty 99.99.99\n')
                with self.assertRaises(ValueError):
                    module.check_app_version()


if __name__ == '__main__':
    unittest.main()
