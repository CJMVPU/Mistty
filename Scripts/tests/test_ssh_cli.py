"""Run +ssh against a local process double, never a network host."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

BINARY = os.environ.get('MISTTY_TEST_BINARY') or os.environ.get('CGHOSTTY_TEST_BINARY')
TERMINFO_SOURCE = Path(__file__).resolve().parents[2] / 'Resources/Terminfo/ghostty.terminfo'


@unittest.skipUnless(BINARY, 'set MISTTY_TEST_BINARY to a built mistty executable')
class SshCliTests(unittest.TestCase):
    def test_executable_text_without_a_shebang_is_not_run_as_a_shell(self):
        with tempfile.TemporaryDirectory() as directory:
            client = Path(directory) / 'invalid-client'
            client.write_text('exit 79\n')
            client.chmod(0o700)
            result = subprocess.run([BINARY, '+ssh', f'--ssh={client}', '--terminfo=false', 'test.invalid'],
                                    capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stderr, f'Error: failed to run {client}: InvalidExe\n'.encode())

    def test_raw_arguments_inherited_stdin_and_signal_status(self):
        with tempfile.TemporaryDirectory() as directory:
            client = Path(directory) / 'local-client'
            client.write_text(f'#!{sys.executable}\n'
                              'import os, signal, sys\n'
                              'os.write(1, os.fsencode(sys.argv[-1]) + sys.stdin.buffer.read())\n'
                              'os.kill(os.getpid(), signal.SIGTERM)\n')
            client.chmod(0o700)
            result = subprocess.run([BINARY, '+ssh', f'--ssh={client}', '--terminfo=false', '--', b'\xff'],
                                    input=b'input\x00', capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 143)
            self.assertEqual(result.stdout, b'\xffinput\x00')

    def test_cache_is_written_after_success_and_skips_later_installs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record = root / 'install-log'
            client = root / 'local-client'
            client.write_text(f'#!{sys.executable}\n' + """
import os, sys
if sys.argv[1] == '-G':
    print('hostname remote.invalid\\nuser local')
elif 'ControlMaster=yes' in sys.argv:
    sys.stdin.buffer.read()
    with open(os.environ['SSH_INSTALL_LOG'], 'a') as log:
        log.write('installed\\n')
else:
    sys.exit(int(os.environ['SSH_FINAL_STATUS']))
""")
            client.chmod(0o700)
            args = [BINARY, '+ssh', f'--ssh={client}', 'alias.invalid']
            env = dict(os.environ, XDG_STATE_HOME=directory, SSH_INSTALL_LOG=str(record))
            cache = root / 'mistty' / 'ssh_cache'
            failed = subprocess.run(args, env=dict(env, SSH_FINAL_STATUS='19'), capture_output=True, timeout=5)
            self.assertEqual(failed.returncode, 19)
            self.assertFalse(cache.exists())
            for _ in range(2):
                subprocess.run(args, env=dict(env, SSH_FINAL_STATUS='0'), check=True, capture_output=True, timeout=5)
            self.assertEqual(record.read_text().splitlines(), ['installed', 'installed'])
            self.assertEqual(cache.read_text().split('|')[0], 'local@remote.invalid')
            self.assertEqual(cache.stat().st_mode & 0o777, 0o600)

    def test_environment_and_installer(self):
        for forward, install, fail, expected in (
            (True, False, False, 'xterm-256color'),
            (False, False, False, 'test-inherited-term'),
            (False, True, False, 'xterm-ghostty'),
            (True, True, False, 'xterm-ghostty'),
            (False, True, True, 'xterm-256color'),
        ):
            with self.subTest(forward=forward, install=install, fail=fail), tempfile.TemporaryDirectory() as directory:
                record = Path(directory) / 'calls.jsonl'
                fake = Path(directory) / 'ssh'
                fake.write_text(f'#!{sys.executable}\n' + '''import json,os,sys
args = sys.argv[1:]
if "-G" in args:
    print("hostname example.invalid\\nuser regression")
    sys.exit(0)
installer = any(a.startswith("sh -c ") for a in args)
payload = sys.stdin.buffer.read() if installer else b""
with open(os.environ["CGHOSTTY_SSH_TEST_RECORD"], "a") as output:
    output.write(json.dumps(dict(args=args, term=os.environ.get("TERM"), installer=installer, terminfo=payload.hex())) + "\\n")
if installer:
    print("SSH-AUTH-TEST", file=sys.stderr)
    sys.exit(int(os.environ["CGHOSTTY_SSH_TEST_FAIL"]))
''')
                fake.chmod(0o755)
                env = os.environ.copy()
                env.update(TERM='test-inherited-term', CGHOSTTY_SSH_TEST_RECORD=str(record),
                           CGHOSTTY_SSH_TEST_FAIL=str(int(fail)))
                result = subprocess.run([
                    BINARY, '+ssh', f'--ssh={fake}', '--cache=false',
                    f'--forward-env={str(forward).lower()}', f'--terminfo={str(install).lower()}',
                    '--', '-o', 'SetEnv=EDITOR=vim', 'example.invalid',
                ], env=env, capture_output=True, timeout=20)
                self.assertEqual(result.returncode, 0, result.stderr.decode(errors='replace'))
                calls = [json.loads(line) for line in record.read_text().splitlines()]
                session = calls[-1]
                self.assertFalse(session['installer'])
                self.assertEqual(session['term'], expected)
                self.assertIn('SetEnv=EDITOR=vim', session['args'])
                self.assertFalse(any('SetEnv=TERM=' in arg for arg in session['args']))
                self.assertEqual('SendEnv=COLORTERM' in session['args'], forward)
                if install:
                    setup = calls[0]
                    self.assertTrue(setup['installer'])
                    self.assertEqual(bytes.fromhex(setup['terminfo']), TERMINFO_SOURCE.read_bytes())
                    command = setup['args'][-1]
                    self.assertIn('tic -x -o ~/.terminfo -', command)
                    self.assertIn('infocmp -x xterm-ghostty', command)
                    self.assertIn(b'SSH-AUTH-TEST', result.stderr)


if __name__ == '__main__':
    unittest.main()
