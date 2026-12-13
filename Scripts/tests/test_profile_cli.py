"""Exercise settings isolation with the packaged CLI in a disposable home."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import uuid

BINARY = os.environ.get('MISTTY_TEST_BINARY')


@unittest.skipUnless(BINARY, 'set MISTTY_TEST_BINARY to the built Mistty CLI')
class ProfileCliTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name).resolve()
        self.env = dict(HOME=str(self.home), CFFIXED_USER_HOME=str(self.home), XDG_STATE_HOME=str(self.home),
                        PATH='/usr/bin:/bin:/usr/sbin:/sbin')

    def cli(self, *args):
        binary = Path(BINARY).resolve()
        return subprocess.check_output([binary, *args], env=self.env, cwd=self.home, timeout=10, text=True)

    def test_default_sources_use_only_settings_json(self):
        base = self.home / 'Library/Application Support'
        original = base / 'example.retired'
        current = base / 'com.cjmvpu.mistty'
        self.assertFalse(os.path.lexists(Path(BINARY).with_name('cghostty')))
        self.assertNotIn('font-size = 27', self.cli('+show-config'))
        original.mkdir(parents=True, exist_ok=True)
        source = original / 'config.ghostty'
        source.write_text('font-size = 27\n')
        self.assertNotIn('font-size = 27', self.cli('+show-config'))
        current.mkdir(parents=True, exist_ok=True)
        (current / 'config.mistty').write_bytes(source.read_bytes())
        self.assertNotIn('font-size = 27', self.cli('+show-config'))
        for profile, size in [(original, 28), (current, 29)]:
            settings = profile / 'Settings/settings.json'
            settings.parent.mkdir(parents=True, exist_ok=True)
            values = {'font-size': str(size), 'font-family': 'Menlo'}
            settings.write_text(json.dumps({'schema': 1, 'revision': str(uuid.uuid4()),
                                            'current': {'layers': [], 'values': values}}))
            before = {p: p.read_bytes() for p in base.rglob('*') if p.is_file()}
            for _ in range(2):
                result = self.cli('+show-config')
                self.assertNotIn('font-size = 27', result)
                self.assertNotIn('font-size = 28', result)
                if profile == current:
                    self.assertIn('font-size = 29', result)
                    self.assertIn('Menlo', result)
            for path, data in before.items():
                self.assertEqual(path.read_bytes(), data)

    def test_retired_cursor_mode_preserves_other_settings(self):
        settings = self.home / 'Library/Application Support/com.cjmvpu.mistty/Settings/settings.json'
        settings.parent.mkdir(parents=True)
        current = {'layers': [{'source': str(self.home / 'old.conf'), 'text': 'cursor-effect-mode = responsive\n'}],
                   'values': {'cursor-effect-mode': 'instant', 'cursor-effect': 'false', 'font-size': '27'}}
        source = json.dumps({'schema': 1, 'revision': str(uuid.uuid4()), 'current': current})
        settings.write_text(source)
        result = self.cli('+show-config')
        self.assertIn('cursor-effect = false', result)
        self.assertIn('font-size = 27', result)
        self.assertNotIn('cursor-effect-mode', result)
        self.assertEqual(settings.read_text(), source)

    def test_incomplete_records_cannot_override_defaults(self):
        settings = self.home / 'Library/Application Support/com.cjmvpu.mistty/Settings/settings.json'
        settings.parent.mkdir(parents=True)
        for missing in ('revision', 'layers'):
            with self.subTest(missing=missing):
                record = dict(schema=1, revision=str(uuid.uuid4()), current=dict(layers=[], values={'font-size': '27'}))
                del (record if missing == 'revision' else record['current'])[missing]
                source = json.dumps(record)
                settings.write_text(source)
                self.assertNotIn('font-size = 27', self.cli('+show-config'))
                self.assertEqual(settings.read_text(), source)

    def test_old_cache_is_never_reused(self):
        old = self.home / 'cghostty/ssh_cache'
        new = self.home / 'mistty/ssh_cache'
        old.parent.mkdir()
        old.touch()
        self.cli('+ssh-cache', '--add=new.invalid')
        self.assertIn(b'new.invalid', new.read_bytes())
        self.assertEqual(old.read_bytes(), b'')

    def test_explicit_config_files_still_work(self):
        source = self.home / 'config.mistty'
        source.write_text('font-size = 27\n')
        self.assertEqual(self.cli('+validate-config', f'--config-file={source}'), '')
        source.write_text('font-size = invalid\n')
        invalid = subprocess.run([BINARY, '+validate-config', f'--config-file={source}'], env=self.env,
                                 cwd=self.home, capture_output=True, timeout=10, text=True)
        self.assertEqual(invalid.returncode, 1)
        self.assertIn('font-size', invalid.stdout + invalid.stderr)
        self.assertEqual(self.cli('+validate-config'), '')

    def test_current_names_survive_both_settings_inputs(self):
        root = self.home / 'Library/Application Support/com.cjmvpu.mistty'
        settings = root / 'Settings/settings.json'
        settings.parent.mkdir(parents=True)
        for values in (True, False):
            original = {'window-theme': 'mistty', 'font-size': '27', 'theme': 'Mistty Default Dark'}
            text = ''.join(f'{k} = {v}\n' for k, v in original.items())
            layers = [] if values else [{'source': str(root / 'explicit.conf'), 'text': text}]
            source = json.dumps({'schema': 1, 'revision': str(uuid.uuid4()),
                                 'current': {'layers': layers, 'values': original if values else {}}})
            settings.write_text(source)
            result = self.cli('+show-config')
            for key, value in original.items():
                self.assertIn(f'{key} = {value}', result)
            self.assertEqual(settings.read_text(), source)
