import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / 'build.py'
spec = importlib.util.spec_from_file_location('managed_build', SCRIPT)
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


class BuildEntryTests(unittest.TestCase):
    def setUp(self):
        metal = patch.object(build, 'metal_toolchain', return_value=None)
        self.metal = metal.start()
        self.addCleanup(metal.stop)

    def test_terminal_suite_selection_and_failure_exit(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(build, 'ROOT', Path(directory)), \
                patch.object(build, 'native_build') as prepare, patch.object(build, 'build_terminal_tool', return_value=7) as tool:
            self.assertEqual(build.run('test', ['--suite', 'grid', '--suite', 'images', '--sanitize']), 7)
            self.assertTrue(prepare.call_args.args[0].inputs_only)
            tool.assert_called_once_with(Path(directory).resolve() / 'macos/build', True, ['grid', 'images'])

    def test_core_alias_only_prepares_native_inputs(self):
        with patch.object(build.subprocess, 'run') as run:
            build.run('core', ['-Doptimize=ReleaseFast', '-Dversion-string=1.2.3', '-Demit-docs=true'])
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0][1:], [
                'scripts/native_inputs.py', '--optimize', 'ReleaseFast', '--version', '1.2.3', '--docs'])

    def test_separate_metal_toolchain_is_visible_to_xcode(self):
        self.metal.return_value = ('metal-id', '/tools/Metal')
        with patch.object(build.subprocess, 'run') as run:
            build.run('native', ['--version', '1.2.3'])
            self.assertEqual(run.call_args.args[0][:3], ['xcodebuild', '-toolchain', 'metal-id'])
            self.assertEqual(run.call_args.kwargs['env']['EXTERNAL_TOOLCHAINS_DIR'], '/tools/Metal')

    def test_native_resource_probe_option_survives_managed_forwarding(self):
        arguments = ['--action', 'test', '--resource-probe-surfaces', '8',
                     '--only-testing', 'GhosttyTests/RendererResourceProbeTests']
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'VERSION').write_text('1.0.0')
            bundle = root / 'tests.xcresult'
            with patch.object(build, 'ROOT', root), patch.object(
                    build.subprocess, 'run') as run:
                run.return_value.returncode = 7
                self.assertEqual(build.run('native', [*arguments, '--result-bundle', str(bundle)]), 7)
                self.assertEqual(run.call_args_list[0].args[0][1:], [
                    'scripts/native_inputs.py', '--optimize', 'Debug', '--version', '1.0.0'])
                command = run.call_args.args[0]
                self.assertEqual(command[0], 'xcodebuild')
                self.assertIn('CGHOSTTY_RESOURCE_SURFACES=8', command)
                self.assertEqual(command[command.index('-only-testing') + 1], 'GhosttyTests/RendererResourceProbeTests')
                self.assertEqual(command[command.index('-resultBundlePath') + 1], bundle.resolve())
                self.assertEqual(set(run.call_args.kwargs['env']), {'HOME', 'PATH'})

    def test_skip_core_checks_archive_before_running_xcode(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch.object(build, 'ROOT', root), patch.object(build.subprocess, 'run') as run:
                run.return_value.returncode = 0
                build.run('native', ['--skip-core', '--version', '1.2.3-dev+rev',
                                     '--configuration', 'ReleaseLocal'])
                record, xcode = [call.args[0] for call in run.call_args_list]
                self.assertEqual(record[2:], ['--optimize', 'ReleaseFast',
                                              '--version', '1.2.3-dev+rev', '--check'])
                self.assertEqual(xcode[0], 'xcodebuild')
                self.assertIn('MARKETING_VERSION=1.2.3', xcode)
                self.assertIn('CGHOSTTY_VERSION=1.2.3-dev+rev', xcode)

    def test_native_clean_does_not_generate_inputs(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(build, 'ROOT', Path(directory)), \
                patch.object(build.subprocess, 'run') as run:
            build.run('native', ['--action', 'clean', '--version', '1.0.0'])
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0][-1], 'clean')

    def test_invalid_terminal_option_cannot_start_a_build(self):
        with patch.object(build.subprocess, 'run') as run, patch('sys.stderr'), self.assertRaises(SystemExit):
            build.run('test', ['--target=unsupported'])
        run.assert_not_called()
