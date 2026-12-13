#!/usr/bin/env python3
"""Build the macOS app and run native terminal tests or benchmarks."""
import argparse
from contextlib import contextmanager
import fcntl
import os
import importlib.util
import platform
import plistlib
import re
import sys
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
result_spec = importlib.util.spec_from_file_location('test_results', ROOT / 'scripts/test-results.py')
results = importlib.util.module_from_spec(result_spec)
result_spec.loader.exec_module(results)


@contextmanager
def build_lock(root):
    """Serialize managed builds and cleanup; the OS releases the lock on exit."""
    path = root / '.cghostty-build.lock'
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def native_options(arguments):
    parser = argparse.ArgumentParser(prog='build.py native', allow_abbrev=False)
    parser.add_argument('--action', choices=('build', 'test', 'clean'), default='build')
    parser.add_argument('--configuration', choices=('Debug', 'ReleaseLocal', 'Release'), default='Debug')
    parser.add_argument('--version')
    parser.add_argument('--build-dir', type=Path)
    parser.add_argument('--result-bundle', type=Path)
    parser.add_argument('--inputs-only', action='store_true')
    parser.add_argument('--docs', action='store_true', help='generate HTML and manual pages with pandoc')
    parser.add_argument('--skip-core', action='store_true')
    parser.add_argument('--ui-tests', action='store_true')
    parser.add_argument('--only-testing', action='append', default=[])
    parser.add_argument('--resource-probe-surfaces', type=int, default=0, choices=range(33), metavar='0..32')
    parser.add_argument('--clock-experiment', choices=('metal',))
    options = parser.parse_args(arguments)
    if options.inputs_only and options.action != 'build':
        parser.error('--inputs-only requires --action build')
    if options.action != 'test' and (options.result_bundle or options.ui_tests or
                                     options.only_testing or options.resource_probe_surfaces):
        parser.error('test options require --action test')
    if options.clock_experiment and options.configuration != 'ReleaseLocal':
        parser.error('clock experiments require --configuration ReleaseLocal')
    return options


def metal_toolchain():
    # Newer Xcode releases distribute Metal as a separate toolchain.
    binary = Path(subprocess.check_output(['xcrun', '--find', 'metal'], text=True).strip())
    for path in binary.parents:
        if path.suffix == '.xctoolchain' and path.name != 'XcodeDefault.xctoolchain':
            with (path / 'ToolchainInfo.plist').open('rb') as source:
                return plistlib.load(source)['Identifier'], str(path.parent)
    return None


def native_build(options, selected):
    if platform.system() != 'Darwin' or platform.machine() != 'arm64' or int(platform.mac_ver()[0].split('.')[0]) < 27:
        raise ValueError('Mistty requires macOS 27 or newer on Apple Silicon')
    macos = ROOT / 'macos'
    version = options.version or (ROOT / 'VERSION').read_text().strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.+-]+)?', version):
        raise ValueError(f'Invalid app version {version!r}')
    if options.action != 'clean':
        optimize = 'Debug' if options.configuration == 'Debug' else 'ReleaseFast'
        prepare = [sys.executable, 'scripts/native_inputs.py', '--optimize', optimize, '--version', version]
        if options.docs:
            prepare.append('--docs')
        if options.skip_core:
            prepare.append('--check')
        subprocess.run(prepare, cwd=ROOT, check=True)
        if options.inputs_only:
            return 0
    if options.build_dir:
        build_dir = options.build_dir.expanduser().resolve()
    elif options.action == 'test':
        build_dir = results.default_build_dir(ROOT)
    else:
        build_dir = macos / 'build'
    command = ['xcodebuild', '-project', macos / 'Ghostty.xcodeproj', '-scheme', 'Ghostty',
               '-configuration', options.configuration, '-destination', 'platform=macOS,arch=arm64',
               '-derivedDataPath', build_dir / 'DerivedData', f'SYMROOT={build_dir}',
               'ARCHS=arm64', 'ONLY_ACTIVE_ARCH=YES', f'MARKETING_VERSION={re.split("[-+]", version)[0]}',
               f'CGHOSTTY_VERSION={version}']
    conditions = []
    if options.action == 'test':
        conditions.append('CGHOSTTY_TESTING')
        command.extend(['ENABLE_TESTABILITY=YES', f'CGHOSTTY_RESOURCE_SURFACES={options.resource_probe_surfaces}'])
        if not options.ui_tests:
            command.extend(['-skip-testing', 'GhosttyUITests'])
        for selection in selected:
            command.extend(['-only-testing', selection])
        command.extend(['-resultBundlePath', options.result_bundle.expanduser().resolve()])
    if options.clock_experiment:
        conditions.append('CGHOSTTY_CLOCK_EXPERIMENT')
    if conditions:
        command.append('SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) ' + ' '.join(conditions))
    # Test shells should inherit neither the checkout cwd nor developer overrides.
    env = {'HOME': str(Path.home()), 'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'}
    metal = metal_toolchain() if options.action != 'clean' else None
    if metal:
        identifier, env['EXTERNAL_TOOLCHAINS_DIR'] = metal
        command[1:1] = ['-toolchain', identifier]
    return subprocess.run([*command, options.action], cwd=Path.home(), env=env).returncode


def build_terminal_tool(prefix, sanitize, suites=None):
    sources = ROOT / 'macos/Sources'
    session = sources / 'Session'
    native = ROOT / 'native-out/native'
    # The parser, stream, formatters and reflow run directly against the
    # production sources. Capture stops before GPU upload and never starts the app.
    inputs = sorted((sources / 'TerminalCore').rglob('*.swift'))
    inputs.extend(sorted(session.glob('Session*.swift')))
    inputs.extend(session / f'Bridge/Ghostty.{name}.swift' for name in (
        'SessionNotices', 'SessionLayout', 'SessionGrid', 'VTDispatch', 'OSCDispatch',
        'ControlStrings', 'TerminalWriteFrame', 'SessionVTStream', 'IOCommands', 'PointerPattern'))
    inputs.extend(sources / 'Renderer' / f'{name}.swift' for name in (
        'Bridge/Ghostty.Viewport', 'TerminalViewportFrame', 'TerminalViewportRow', 'TerminalViewportLinks',
        'TerminalImageTexture', 'TerminalImageCapture', 'TerminalImagePlacements', 'TerminalImagePlane', 'TerminalSearchHighlights',
        'PatternDefeatingSort', 'TerminalImageCache', 'Bridge/Ghostty.ImageTexture'))
    inputs.extend([sources / 'Renderer/TerminalSymbol.swift', native / 'ReferenceSymbols.swift',
                   sources / 'App/Bridge/Ghostty.ProcessEnvironment.swift',
                   native / 'App/CommandCatalog.swift', ROOT / 'src/build/Wyhash.swift'])
    benchmark = ROOT / 'src/benchmark'
    tests = ROOT / 'src/terminal/tests/native'
    if suites is not None:
        inputs.extend(benchmark / name for name in ('Arguments.swift', 'CorpusRandom.swift', 'ReplayGrid.swift'))
        inputs.extend(sorted(tests.glob('*.swift')))
    else:
        inputs.extend(sorted(benchmark.glob('*.swift')))
    output = prefix / 'bin' / ('ghostty-bench' if suites is None else 'terminal-tests')
    output.parent.mkdir(parents=True, exist_ok=True)
    target = ['-target', 'arm64-apple-macos27.0']
    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        child = Path(work) / 'SessionChild.o'
        result = Path(work) / output.name
        subprocess.run(['xcrun', 'clang', *target, '-O2', '-c', session / 'SessionChild.c', '-o', child], check=True)
        flags = ['-Onone', '-sanitize=address'] if sanitize else ['-O']
        if suites is not None:
            flags.append('-DCGHOSTTY_TEST_NATIVE')
        link = ['-sectcreate', '__TEXT', '__cg_unicode', native / 'TerminalUnicode.bin',
                '-sectalign', '__TEXT', '__cg_unicode', '8']
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-whole-module-optimization',
                        '-warnings-as-errors', '-DCGHOSTTY_REPLAY', '-module-name', 'TerminalReplay', *target, *flags,
                        '-I', ROOT / 'include', '-I', native / 'Wuffs', '-import-objc-header', session / 'SessionChild.h',
                        *[part for arg in link for part in ('-Xlinker', arg)], '-o', result,
                        child, ROOT / 'native-out/lib/libpcre2-wuffs.a', *inputs], cwd=ROOT, check=True)
        if suites is not None:
            result.replace(output)
            return subprocess.run([output, tests / 'fixtures', *suites], cwd=ROOT).returncode
        generator = Path(work) / 'ghostty-gen'
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-warnings-as-errors',
                        *target, *flags, '-o', generator, ROOT / 'src/benchmark/Arguments.swift',
                        ROOT / 'src/benchmark/CorpusRandom.swift', *sorted((ROOT / 'src/synthetic').glob('*.swift'))],
                       cwd=ROOT, check=True)
        generator.replace(output.with_name(generator.name))
        result.replace(output)
    print(output.with_name('ghostty-gen'))
    print(output)
    return 0


def run(mode, arguments):
    if mode == 'test':
        mode = 'test-native'
    if mode in ('bench', 'test-native'):
        parser = argparse.ArgumentParser(prog=f'build.py {mode}', allow_abbrev=False)
        if mode == 'test-native':
            parser.add_argument('--suite', action='append', default=[])
        parser.add_argument('--prefix', type=Path, default=ROOT / 'macos/build')
        parser.add_argument('--sanitize', action='store_true')
        options = parser.parse_args(arguments)
        with build_lock(ROOT):
            prepare = native_options(['--configuration', 'ReleaseLocal', '--inputs-only'])
            native_build(prepare, [])
            return build_terminal_tool(options.prefix.expanduser().resolve(), options.sanitize,
                                       options.suite if mode == 'test-native' else None)
    if mode == 'core':
        # Compatibility for scripts which prepared the old archive separately.
        translated = ['--inputs-only']
        for arg in arguments:
            if arg in ('-Doptimize=Debug', '-Doptimize=ReleaseFast'):
                translated.extend(['--configuration', 'Debug' if arg.endswith('Debug') else 'ReleaseLocal'])
            elif arg.startswith('-Dversion-string='):
                translated.extend(['--version', arg.split('=', 1)[1]])
            elif arg == '-Demit-docs=true':
                translated.append('--docs')
            else:
                translated.append(arg)
        return run('native', translated)
    # The retention helper and argparse must see the same option values.
    arguments = [part for arg in arguments
                 for part in (arg.split('=', 1) if arg.startswith('--') and '=' in arg else [arg])]
    arguments = results.normalize_selections(arguments)
    options = native_options(arguments)
    with build_lock(ROOT):
        arguments, directory = results.prepare(ROOT, arguments)
        selected = results.selections(arguments)
        bundle = results.option(arguments, '--result-bundle')
        if bundle:
            options.result_bundle = Path(bundle).expanduser().resolve()
        try:
            code = native_build(options, selected)
            if code == 0 and options.action == 'test':
                results.verify(options.result_bundle, selected)
            return code
        finally:
            if directory is not None:
                results.maintain(directory)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['core', 'test', 'native', 'bench', 'test-native'])
    parser.add_argument('arguments', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    try:
        return run(args.mode, args.arguments)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'Build failed: {error}\n')


if __name__ == '__main__':
    raise SystemExit(main())
