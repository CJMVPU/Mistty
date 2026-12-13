"""Exercise upgrade paths with the packaged CLI in a disposable home."""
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

    def test_fresh_and_repeat_upgrade(self):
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
        self.assertIn('font-size = 27', self.cli('+show-config'))
        for profile, size in [(original, 28), (current, 29)]:
            settings = profile / 'Settings/settings.json'
            settings.parent.mkdir(parents=True, exist_ok=True)
            values = {'font-size': str(size), 'font-family': 'Menlo'}
            settings.write_text(json.dumps({'schema': 1, 'revision': str(uuid.uuid4()),
                                            'current': {'layers': [], 'values': values}}))
            before = {p: p.read_bytes() for p in base.rglob('*') if p.is_file()}
            for _ in range(2):
                result = self.cli('+show-config')
                self.assertIn(f'font-size = {size if profile == current else 27}', result)
                if profile == current:
                    self.assertIn('Menlo', result)
            for path, data in before.items():
                self.assertEqual(path.read_bytes(), data)

    def test_old_cache_is_never_reused(self):
        old = self.home / 'cghostty/ssh_cache'
        new = self.home / 'mistty/ssh_cache'
        old.parent.mkdir()
        old.touch()
        self.cli('+ssh-cache', '--add=new.invalid')
        self.assertIn(b'new.invalid', new.read_bytes())
        self.assertEqual(old.read_bytes(), b'')

    def test_upgrade_does_not_discard_other_values_or_edit_the_file(self):
        root = self.home / 'Library/Application Support/com.cjmvpu.mistty'
        settings = root / 'Settings/settings.json'
        settings.parent.mkdir(parents=True)
        for values in (True, False):
            original = {'claude-compatibility': 'true', 'window-theme': 'ghostty',
                        'font-size': '27', 'theme': 'Ghostty Default Style Dark', 'term': 'xterm-ghostty'}
            text = ''.join(f'{k} = {v}\n' for k, v in original.items())
            layers = [] if values else [{'source': str(root / 'config.mistty'), 'text': text}]
            source = json.dumps({'schema': 1, 'revision': str(uuid.uuid4()),
                                 'current': {'layers': layers, 'values': original if values else {}}})
            settings.write_text(source)
            result = self.cli('+show-config')
            self.assertIn('font-size = 27', result)
            self.assertIn('window-theme = mistty', result)
            self.assertIn('theme = Mistty Default Dark', result)
            self.assertNotIn('claude-compatibility', result)
            self.assertNotIn('ghostty', result.lower())
            self.assertEqual(settings.read_text(), source)
