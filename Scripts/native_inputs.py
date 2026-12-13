#!/usr/bin/env python3
"""Prepare the resources and two upstream C libraries consumed by Xcode."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / '.native-cache'
OUT = ROOT / 'native-out'
PINS = ROOT / 'Dependencies/native-dependencies.json'
BRIDGE = ROOT / 'Sources/App/Bridge'
OPTIONS = BRIDGE / 'OptionDefinitions.swift'
BINDINGS = BRIDGE / 'ConfigurationKeyBindings.swift'
TEMPLATES = {
    'mistty.fish': 'fish/vendor_completions.d/mistty.fish',
    '_mistty': 'zsh/site-functions/_mistty',
    'mistty.bash': 'bash-completion/completions/mistty.bash',
    'mistty.sublime-syntax': 'bat/syntaxes/mistty.sublime-syntax',
    'mistty.vim': 'vim/vimfiles/syntax/mistty.vim',
}
PCRE = """chartables auto_possess chkdint compile compile_cgroup compile_class config context
convert dfa_match error extuni find_bracket jit_compile maketables match match_data match_next
newline ord2utf pattern_info script_run serialize string_utils study substitute substring
tables ucd valid_utf xclass""".split()
PCRE_FLAGS = """HAVE_CONFIG_H PCRE2_CODE_UNIT_WIDTH=8 PCRE2_STATIC SUPPORT_PCRE2_8 SUPPORT_UNICODE
HAVE_ASSERT_H HAVE_BUILTIN_MUL_OVERFLOW HAVE_BUILTIN_UNREACHABLE HAVE_ATTRIBUTE_UNINITIALIZED
HAVE_DIRENT_H HAVE_SYS_STAT_H HAVE_SYS_TYPES_H HAVE_UNISTD_H HAVE_SETRLIMIT""".split()
WUFFS_MODULES = 'AUX__BASE AUX__IMAGE BASE ADLER32 CRC32 DEFLATE JPEG PNG ZLIB'.split()
WUFFS = 'release/c/wuffs-v0.4.c'
LICENSES = {
    'wenkai/OFL.txt': 'LXGW-WenKai-OFL.txt',
    'symbols/LICENSE': 'SymbolsNerdFont.txt',
    'unicode/licenses/LICENSE_unicode': 'Unicode.txt',
    'pcre2/COPYING': 'MisttyRegex.txt',
    'wuffs/LICENSE': 'MisttyImage.txt',
    'wuffs/LICENSE-MIT': 'MisttyImage-MIT.txt',
    'wuffs/LICENSE-APACHE': 'MisttyImage-Apache.txt',
}
FONTS = ['wenkai/LXGWWenKaiMono-Medium.ttf', 'symbols/SymbolsNerdFont-Regular.ttf']


def sha(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def fingerprint(base, paths):
    digest = hashlib.sha256()
    for path in sorted(paths):
        if path.is_symlink():
            value = 'link:' + os.readlink(path)
        elif path.is_file():
            value = sha(path)
        else:
            continue
        digest.update(f'{path.relative_to(base)}\0{value}\0'.encode())
    return digest.hexdigest()


def recipe(args, swift):
    paths = [Path(__file__).resolve(), PINS, OPTIONS, BINDINGS, ROOT / 'LICENSE']
    for glob in ('Scripts/Build/Generate*.swift', 'Scripts/Build/Wyhash.swift', 'Scripts/Build/mdgen/*.md', 'Resources/Config/options.json',
                 'Resources/Input/actions.json', 'Resources/CLI/commands.json', 'Resources/Editors/**/*',
                 'Resources/ShellIntegration/**/*', 'Resources/Terminfo/mistty.terminfo'):
        paths.extend(ROOT.glob(glob))
    sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-build-version'], text=True)
    return dict(version=args.version, optimize=args.optimize, docs=args.docs, swift=swift,
                sdk=sdk.strip(), sources=fingerprint(ROOT, paths))


def current(out, inputs):
    stamp = out / '.manifest'
    if not stamp.is_file() or stamp.is_symlink():
        return False
    try:
        record = json.loads(stamp.read_text())
    except ValueError:
        return False
    return record == {'inputs': inputs, 'outputs': fingerprint(out, (p for p in out.rglob('*') if p != stamp))}


def fetch(pin, work):
    digest = pin['sha256']
    if not re.fullmatch('[0-9a-f]{64}', digest):
        raise ValueError('Invalid dependency digest')
    archive = CACHE / (digest + '.tar.gz')
    if archive.is_file() and sha(archive) == digest:
        return archive
    temp = work / archive.name
    subprocess.run(['curl', '--proto', '=https', '-fsSL', '--retry', '2', '-o', temp, pin['url']], check=True)
    if sha(temp) != digest:
        raise ValueError(f"SHA-256 mismatch for {pin['url']}")
    temp.replace(archive)
    return archive


def unpack(name, pin, work):
    archive = fetch(pin, work)
    with tarfile.open(archive, 'r:gz') as package:
        for member in package:
            if not member.isfile():
                continue
            path = Path(member.name).relative_to(pin['directory'])
            if path.is_absolute() or '..' in path.parts:
                raise ValueError(f'Invalid archive path {path}')
            if path.name.startswith('._'):
                continue
            source = f'{name}/{path}'
            if not (source in LICENSES or source in FONTS or source == f'wuffs/{WUFFS}' or
                    source.startswith(('unicode/ucd/', 'pcre2/src/')) or
                    (name == 'themes' and path.suffix != '.md')):
                continue
            target = work / source
            target.parent.mkdir(parents=True, exist_ok=True)
            with package.extractfile(member) as stream, target.open('xb') as output:
                shutil.copyfileobj(stream, output)


def libraries(work, stage, optimize):
    src = work / 'pcre2/src'
    for path in ('pcre2.h.generic', 'config.h.generic', 'pcre2_chartables.c.dist'):
        shutil.copyfile(src / path, (src / path).with_suffix(''))
    module = stage / 'native/MisttyImage'
    module.mkdir(parents=True)
    shutil.copyfile(work / 'wuffs' / WUFFS, module / 'MisttyImage.h')
    (module / 'module.modulemap').write_text('module MisttyImage [system] { header "MisttyImage.h" export * }\n')
    wuffs = ['WUFFS_IMPLEMENTATION', 'WUFFS_CONFIG__MODULES']
    wuffs.extend('WUFFS_CONFIG__MODULE__' + name for name in WUFFS_MODULES)
    sources = [(src / f'pcre2_{name}.c', PCRE_FLAGS) for name in PCRE] + [(work / 'wuffs' / WUFFS, wuffs)]

    def compile_source(pair):
        source, defines = pair
        name = 'MisttyImage' if source.name == Path(WUFFS).name else source.stem.replace('pcre2_', 'MisttyRegex_')
        output = work / (name + '.o')
        subprocess.run(['xcrun', '--sdk', 'macosx', 'clang', '-target', 'arm64-apple-macos27.0',
                        '-O0' if optimize == 'Debug' else '-O3', '-I', src,
                        *['-D' + flag for flag in defines], '-c', source, '-o', output], check=True)
        return output

    (stage / 'lib').mkdir()
    with ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 2)) as pool:
        subprocess.run(['xcrun', 'libtool', '-static', '-D', '-o', stage / 'lib/libMisttyNative.a',
                        *pool.map(compile_source, sources)], check=True)


def validate_catalog():
    fields = json.loads((ROOT / 'Resources/Config/options.json').read_text())
    if [f['option']['name'] for f in fields if f['user']] != re.findall(r'\.init\("([^"]+)",', OPTIONS.read_text()):
        raise ValueError('Configuration catalog differs from the native options')
    kinds = BINDINGS.read_text().split('enum Kind: String {', 1)[1].split('\n    }', 1)[0]
    names = re.findall(r'^        case (\w+)(?: = "(\w+)")?$', kinds, re.M)
    actions = json.loads((ROOT / 'Resources/Input/actions.json').read_text())
    if [a['name'] for a in actions] != [raw or name for name, raw in names]:
        raise ValueError('Keybinding catalog differs from the native actions')


def resources(work, stage, args, compiler):
    native = stage / 'native'
    share = stage / 'share'
    app = share / 'mistty'
    for directory in (native / 'Fonts', native / 'App', app / 'licenses', share / 'man'):
        directory.mkdir(parents=True)
    for source in FONTS:
        shutil.copyfile(work / source, native / 'Fonts' / Path(source).name)
    shutil.copyfile(ROOT / 'LICENSE', app / 'licenses/Mistty.txt')
    for source, dest in LICENSES.items():
        shutil.copyfile(work / source, app / 'licenses' / dest)
    (work / 'themes/Ghostty Default Style Dark').rename(work / 'themes/Mistty Default Dark')
    (work / 'themes').rename(app / 'themes')
    shutil.copytree(ROOT / 'Resources/ShellIntegration', app / 'shell-integration', ignore=shutil.ignore_patterns('*.md'))
    terminfo = 'Resources/Terminfo/mistty.terminfo'
    subprocess.run(['tic', '-x', '-o', share / 'terminfo', terminfo], cwd=ROOT, check=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-O', '-warnings-as-errors',
                    'Scripts/Build/GenerateTerminalUnicode.swift', '-o', work / 'generate'], cwd=ROOT, check=True)
    subprocess.run([work / 'generate', work / 'unicode/ucd', native / 'TerminalUnicode.bin', native / 'ReferenceSymbols.swift'],
                   stdout=subprocess.DEVNULL, check=True)
    if sha(native / 'TerminalUnicode.bin') != '0766b22ab5d144dc52ae7dd15a277a0398c3123c35e5d94d2cd146f2a0eae2c8':
        raise ValueError('Unicode tables differ from the pinned reference')
    (share / 'man/.placeholder').touch()
    if args.docs:
        (app / 'doc').mkdir()
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-warnings-as-errors',
                    'Scripts/Build/GenerateEditorResources.swift', 'Scripts/Build/Wyhash.swift',
                    '-o', work / 'catalog'], cwd=ROOT, check=True)
    command = [work / 'catalog',
               'Resources/Config/options.json', 'Resources/CLI/commands.json', args.version, compiler, args.optimize,
               app, terminfo, native / 'App/CommandCatalog.swift']
    for source, dest in TEMPLATES.items():
        (share / dest).parent.mkdir(parents=True)
        command.extend([f'Resources/Editors/{source}.in', share / dest])
    subprocess.run(command, cwd=ROOT, check=True)
    vim = share / 'vim/vimfiles'
    for kind in ('compiler', 'ftdetect', 'ftplugin'):
        shutil.copytree(ROOT / 'Resources/Editors' / kind, vim / kind)
    shutil.copytree(vim, share / 'nvim/site')
    if args.docs:
        for section in ('1', '5'):
            doc = app / f'doc/mistty.{section}'
            man = share / f'man/man{section}/mistty.{section}'
            man.parent.mkdir()
            for fmt, output in [('html', str(doc) + '.html'), ('man', man)]:
                subprocess.run(['pandoc', '--standalone', '--from', 'markdown', '--to', fmt,
                                str(doc) + '.md', '-o', output], check=True)


def prepare(args):
    pins = json.loads(PINS.read_text())
    if not args.probe:
        if OUT.is_symlink() or (OUT.exists() and not OUT.is_dir()):
            raise ValueError(f'Expected a native output directory at {OUT}')
        validate_catalog()
        swift = subprocess.check_output(['xcrun', 'swiftc', '--version'], text=True, stderr=subprocess.STDOUT)
        inputs = recipe(args, swift)
        if current(OUT, inputs):
            return
        if args.check:
            raise ValueError('Missing or stale native inputs. Build without --skip-core first.')
    CACHE.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=CACHE) as temp:
        work = Path(temp)
        names = ['unicode', 'wuffs'] if args.probe else list(pins)
        with ThreadPoolExecutor(max_workers=len(names)) as pool:
            list(pool.map(lambda name: unpack(name, pins[name], work), names))
        if args.probe:
            subprocess.run(['sh', 'Scripts/check-terminal-core.sh', work / 'wuffs' / WUFFS,
                            work / 'unicode/ucd'], cwd=ROOT, check=True)
            return
        stage = work / 'out'
        compiler = re.search(r'Swift version ([\w.]+)', swift)[1]
        with ThreadPoolExecutor(max_workers=1) as pool:
            archive = pool.submit(libraries, work, stage, args.optimize)
            resources(work, stage, args, compiler)
            archive.result()
        if inputs != recipe(args, swift):
            raise ValueError('Native inputs changed during generation')
        record = {'inputs': inputs, 'outputs': fingerprint(stage, stage.rglob('*'))}
        (stage / '.manifest').write_text(json.dumps(record, sort_keys=True))
        previous = work / 'previous'
        if OUT.exists():
            OUT.rename(previous)
        try:
            stage.rename(OUT)
        except OSError:
            if previous.exists():
                previous.rename(OUT)
            raise


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', default=(ROOT / 'VERSION').read_text().strip())
    parser.add_argument('--optimize', choices=['ReleaseFast', 'Debug'], default='Debug')
    parser.add_argument('--docs', action='store_true')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--check', action='store_true')
    mode.add_argument('--probe', action='store_true')
    try:
        prepare(parser.parse_args())
    except (ValueError, OSError, tarfile.TarError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'Native inputs failed: {error}\n')
