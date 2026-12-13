#!/usr/bin/env python3
"""Check source boundaries and reject unsupported build targets; optionally inspect an app."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--app', type=Path)
args = parser.parse_args()

def check(condition, message):
    if not condition:
        raise SystemExit(message)

subprocess.run([sys.executable, str(ROOT / 'Scripts/check-bridge.py')], check=True)

# Xcode includes this source tree through a synchronized group.
native_sources = ROOT / 'Sources'
native_modules = {path.relative_to(native_sources).parts[0]
                  for path in native_sources.rglob('*')
                  if path.is_file() and path.suffix in {'.swift', '.metal', '.c', '.m', '.mm', '.cpp'}}
expected_modules = {'App', 'Session', 'TerminalCore', 'Renderer'}
check(native_modules == expected_modules,
      f'Expected native sources under {sorted(expected_modules)}, found {sorted(native_modules)}')


# Inspect actual source roots so the same gate works on an exported tree.
legacy = [p for p in ROOT.iterdir() if p.is_file() and p.name.endswith(('.zig', '.zig.zon'))]
for folder in ('src', 'Dependencies', 'Sources', 'Tests', 'include', 'Scripts', 'Resources'):
    for directory, children, files in os.walk(ROOT / folder):
        children[:] = [name for name in children if name not in {'.zig-cache', 'zig-pkg', 'zig-out'}]
        legacy.extend(Path(directory) / name for name in files if name.endswith(('.zig', '.zig.zon')))
check(not legacy, f'Retired Zig source or manifest returned: {legacy}')
for path in native_sources.rglob('*.swift'):
    check(not re.search(r'CGHOSTTY_(?:STANDALONE|CORE_TESTS)|@(?:c|_cdecl)\s*\(', path.read_text()),
          f'Retired standalone callback or test binding returned: {path}')

for name in ('src/apprt/gtk',
             'Tests/Fixtures/Terminal/c',
             'include/ghostty',
             'Tests/Fixtures/Terminal/snapshot',
             'src/renderer/shaders/glsl',
             'test/wasm-alloc.mjs',
             'Dependencies/glslang',
             'Dependencies/spirv-cross',
             'Scripts/Build/webgen',
             'example',
             'src/inspector',
             'Dependencies/dcimgui',
             'Dependencies/freetype',
             'Dependencies/libpng',
             'Dependencies/zlib',
             'Sources/App/Bridge/Inspector.swift',
             'Sources/App/Features/Terminal/Surface View/InspectorView.swift',
             'Dependencies/libintl',
             'po',
             'Dependencies/harfbuzz',
             'src/stb',
             'Tests/Fixtures/Terminal/apc/glyph',
             'Resources/Images/cghostty-icon-v2',
             'Resources/Images/cghostty-icon-v3',
             'Resources/Images/Mistty.icon/Assets/Prompt.svg',
             'Resources/Assets.xcassets/AppIconImage.imageset/cghostty.svg',
             'flatpak',
             'snap',
             'nix',
             'dist',
             'test/windows',
             'test/fuzz-libghostty',
             'Sources/App/Helpers/Backport.swift',
             'Sources/App/Features/Terminal/Window Styles/TitlebarTabsVenturaTerminalWindow.swift',
             'Sources/App/Features/Terminal/Window Styles/TerminalTabsTitlebarVentura.xib'):
    check(not (ROOT / name).exists(), f'Out-of-scope source returned: {name}')

# The window compositor is the only presentation path, including screenshots.
config_keys = {field['option']['name'] for field in json.loads((ROOT / 'Resources/Config/options.json').read_text())}
for key in ('render-presentation', 'window-vsync', 'cursor-effect-mode'):
    check(key not in config_keys, f'Removed presentation option returned: {key}')
for folder in ('src/renderer', 'Dependencies/macos', 'Sources'):
    for path in (ROOT / folder).rglob('*'):
        if path.suffix != '.swift':
            continue
        content = path.read_text()
        for token in ('IOSurface', 'CVDisplayLink', 'CADisplayLink', 'nextDrawable',
                      'CGHOSTTY_VIEW_CLOCK', 'CGHOSTTY_LATE_DRAWABLE', 'CGHOSTTY_CORRECTED_CLOCK'):
            check(token not in content, f'Removed presentation API {token} returned: {path}')

project = json.loads(subprocess.check_output([
    'plutil', '-convert', 'json', '-o', '-',
    str(ROOT / 'Mistty.xcodeproj/project.pbxproj')]))
objects = project['objects']
project_configs = objects[objects[project['rootObject']]['buildConfigurationList']]['buildConfigurations']
for ref in project_configs:
    settings = objects[ref]['buildSettings']
    check(settings['ARCHS'] == 'arm64', 'Xcode project enables another architecture')
    check(settings['MTL_LANGUAGE_REVISION'] == 'Metal41', 'The native shaders must use MSL 4.1')
for obj in objects.values():
    target = obj.get('buildSettings', {}).get('MACOSX_DEPLOYMENT_TARGET')
    if target is not None:
        check(target == '27.0', 'All Xcode targets, including tests and plugins, must require macOS 27')
app_configs = [obj for obj in objects.values() if obj.get('buildSettings', {}).get('PRODUCT_NAME') == 'Mistty']
check(len(app_configs) == 3, 'Expected Debug, ReleaseLocal, and Release app configurations')
for obj in app_configs:
    settings = obj['buildSettings']
    check(settings['MACOSX_DEPLOYMENT_TARGET'] == '27.0', 'App deployment target must be macOS 27')
    expected = 'com.cjmvpu.mistty' + ('.debug' if obj['name'] == 'Debug' else '')
    check(settings['PRODUCT_BUNDLE_IDENTIFIER'] == expected, 'App bundle identity mismatch')
    check(settings['EXECUTABLE_NAME'] == 'mistty', 'App executable identity mismatch')

# Check the actual native parser. It must not expose another target or SDK.
for flag in ('--target=x86_64-macos', '--target=aarch64-linux', '--emit-lib-vt', '--emit-lib',
             '--xcframework-target=universal', '--font-backend', '--emit-webdata', '--i18n'):
    result = subprocess.run([sys.executable, 'Scripts/build.py', 'native', flag], cwd=ROOT,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    check(result.returncode == 2 and 'unrecognized arguments' in result.stdout,
          f'Native build did not reject {flag}:\n{result.stdout}')

if args.app:
    app = args.app.resolve()
    with (app / 'Contents/Info.plist').open('rb') as source:
        info = plistlib.load(source)
    check(info['CFBundleIdentifier'] == 'com.cjmvpu.mistty', 'Release app bundle ID mismatch')
    check(info['CFBundleExecutable'] == 'mistty', 'Executable name mismatch')
    check(info['CFBundleName'] == info['CFBundleDisplayName'] == 'Mistty', 'Product name mismatch')
    for path in app.rglob('*'):
        check('ghostty' not in path.name.lower(), f'Retired product name in bundle: {path.name}')
    for resource in ('Mistty.icns', 'Mistty.sdef', 'mistty/licenses/Mistty.txt',
                     'mistty/licenses/MisttyRegex.txt', 'mistty/licenses/MisttyImage.txt',
                     'mistty/themes/Mistty Default Dark', 'mistty/shell-integration/bash/mistty.bash',
                     'mistty/shell-integration/zsh/mistty-integration',
                     'mistty/shell-integration/nushell/vendor/autoload/mistty.nu',
                     'mistty/shell-integration/fish/vendor_conf.d/mistty-shell-integration.fish',
                     'mistty/shell-integration/elvish/lib/mistty-integration.elv',
                     'fish/vendor_completions.d/mistty.fish',
                     'bash-completion/completions/mistty.bash', 'zsh/site-functions/_mistty'):
        check((app / 'Contents/Resources' / resource).is_file(), f'Missing {resource}')
    resources = app / 'Contents/Resources'
    dictionary = (resources / 'Mistty.sdef').read_text()
    check('name="Mistty Suite" code="Msty"' in dictionary and 'Ghst' not in dictionary, 'AppleScript identity mismatch')
    for folder in ('mistty/shell-integration', 'vim', 'nvim', 'bat', 'zsh', 'fish', 'bash-completion'):
        for path in (resources / folder).rglob('*'):
            if path.is_file():
                check(not re.search(rb'ghostty|claude', path.read_bytes(), re.I), f'Legacy shell/editor code in {path.name}')
    for name in ('settings-catalog.json', 'command-reference.json'):
        check(not re.search(rb'ghostty|claude', (resources / 'mistty' / name).read_bytes(), re.I),
              f'Old product identity in {name}')
    check(info['LSMinimumSystemVersion'] == '27.0', 'App must require macOS 27')
    check('SUFeedURL' not in info and 'SUPublicEDKey' not in info, 'Upstream updater metadata remains')
    executables = [app / 'Contents/MacOS/mistty']
    for binary in executables:
        arch = subprocess.check_output(['lipo', '-archs', str(binary)], text=True).strip()
        check(arch == 'arm64', f'{binary} has unexpected architecture: {arch}')
    check(not (app / 'Contents/Frameworks/Sparkle.framework').exists(), 'Upstream updater is bundled')
    check((app / 'Contents/Resources/default.metallib').is_file(), 'Default Metal shader library missing')
    check((app / 'Contents/Resources/mistty/shell-integration').is_dir(), 'Shell integration missing')
    check((app / 'Contents/Resources/mistty/settings-catalog.json').is_file(), 'Settings catalog missing')
    check((app / 'Contents/Resources/mistty/command-reference.json').is_file(), 'CLI reference catalog missing')
    check((app / 'Contents/Resources/mistty/licenses/LXGW-WenKai-OFL.txt').is_file(),
          'Bundled LXGW WenKai font license missing')
    font = app / 'Contents/Resources/mistty/fonts/LXGWWenKaiMono-Medium.ttf'
    check(not font.exists(), 'Default font must be embedded, not duplicated in Resources')
    # Verify the pinned in-memory face in the Mach-O, without requiring an external TTF.
    binary = executables[0].read_bytes()
    font_header = bytes.fromhex('00010000001101000004001047504f53ddbc79b20182bc28000001a447535542')
    offset = binary.find(font_header)
    check(offset >= 0 and hashlib.sha256(binary[offset:offset + 25445000]).hexdigest() ==
          '7a674f448b15a1b3df781c3498973d77f71d270788f7f921080c1344e9d739e1',
          'Executable does not contain the pinned Medium font')
    check(not (app / 'Contents/Resources/locale').exists(), 'Legacy gettext catalogs remain')
    localized = {path.parent.name for path in (app / 'Contents/Resources').glob('*.lproj/CommandPalette.strings')}
    check(localized == {'en.lproj', 'zh-Hans.lproj', 'zh-Hant.lproj', 'ja.lproj'},
          f'Unexpected command palette localizations: {localized}')
    check((app / 'Contents/Resources/terminfo/78/xterm-mistty').exists() or
          (app / 'Contents/Resources/terminfo/x/xterm-mistty').exists(), 'Terminal description missing')
    version = subprocess.check_output([str(executables[0]), '+version'], text=True)
    check(version.startswith('Mistty '), 'CLI identifies as another application')
    defaults = subprocess.check_output([str(executables[0]), '+show-config', '--default'], text=True)
    check('term = xterm-mistty' in defaults.splitlines() and 'claude-compatibility' not in defaults,
          'Terminal identity or default settings mismatch')
    keys = {line.split('=', 1)[0].strip() for line in defaults.splitlines() if '=' in line}
    check(not any(key.startswith(('gtk-', 'linux-cgroup', 'auto-update')) for key in keys),
          'Removed platform/updater configuration is still exposed')
    check(not {'render-presentation', 'window-vsync'} & keys, 'Removed presentation selection remains')
    check('render-frame-latency' in keys, 'Window compositor latency setting is missing')
    check('cursor-effect = true' in defaults.splitlines() and 'cursor-effect-mode' not in keys,
          'Expected the default native cursor effect without a mode selector')
    check(not {'custom-shader', 'custom-shader-animation'} & keys, 'GLSL configuration remains')
    check(not {'class', 'language', 'x11-instance-name'} & keys, 'GTK-only configuration remains')
    help_text = subprocess.check_output([str(executables[0]), '+help'], text=True)
    commands = [line.strip() for line in help_text.splitlines() if line.startswith('  +') and ' ' not in line.strip()]
    check(commands and len(commands) == len(set(commands)), 'Missing or duplicate packaged CLI commands')
    for command in commands:
        advertised = subprocess.check_output([str(executables[0]), command, '--help'])
        check(advertised.strip(), f'{command} has no command-line help')
    check('+new-window' not in help_text and '+new-tab' not in help_text and '+toggle-quick-terminal' not in help_text,
          'GTK-only IPC action remains in the CLI')
    actions = subprocess.check_output([str(executables[0]), '+list-actions'], text=True)
    bindings = subprocess.check_output([str(executables[0]), '+list-keybinds', '--default'], text=True)
    check('inspector' not in actions.lower() and 'inspector' not in bindings.lower(),
          'Removed Inspector action or default binding is still exposed')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)

print('PASS: macOS arm64 scope, independent identity, unsupported targets and removed build options' +
      (', release app architecture/resources/signature' if args.app else ''))
