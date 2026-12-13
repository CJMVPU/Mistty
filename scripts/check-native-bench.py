#!/usr/bin/env python3
"""Run the native benchmark contracts against saved reports from the pre-cutover tool."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / 'scripts/benchmark-fixtures/terminal-replay.json'
spec = importlib.util.spec_from_file_location('replay', ROOT / 'scripts/check-terminal-replay.py')
replay = importlib.util.module_from_spec(spec)
spec.loader.exec_module(replay)


def corpora(directory):
    paths = replay.standard_corpora(directory)
    tests = {
        'empty': '',
        'short': 'abc',
        'tail': '1234567890123456',
        'wide-erase': '界界界\x1b[3G\x1b[2X!\x1b[1G\x1b[P',
        'combining': 'a\u0308 e\u0301 👩\u200d💻 🇨🇳 क्ष 🧑🏽\u200d🚀\r\n' * 27,
        'attributes': '\x1b[1;3;4:3;38;2;55;122;8mDeep\x1b[0m \x1b[48;5;65mgreen\x1b[m',
        'tabs': 'one\ttwo\tthree\x1b[3D\x1b7\r\nchanged\x1b8.',
        'insert-delete': 'ABCDEFG\x1b[4G\x1b[2@ab\x1b[1G\x1b[2P\x1b[2Kcarriage\rstart',
        'margins': 'one\r\ntwo\r\nthree\x1b[2;6r\x1b[6;1H' + '界\r\n' * 60 + '\x1b[r',
        'reverse-index': 'initial\x1b[H\x1bMfirst\x1b[2;1H\x1b[Lnew',
        'links': '\x1b]8;id=ref;https://example.test\x07linked\x1b]8;;\x07 \x1b[31mred\x1b[0m',
        'alternate-reset': 'main\x1b[?1049hsecondary\x1b[?1049l\x1bcreset',
        'split-utf8': 'x' * 4095 + '终端e\u0301' + '\r\nnext',
        'split-osc': 'a' * 4090 + '\x1b]8;id=key;https://example.test\x1b\\X\x1b]8;;\x1b\\',
        'split-csi': 'a' * 4093 + '\x1b[38;2;10;20;30m彩色\x1b[0m',
    }
    for name, text in tests.items():
        path = directory / (name + '.vt')
        path.write_bytes(text.encode())
        paths.append(path)
    return paths


def reports(binary, directory):
    for corpus in corpora(directory):
        for width in (37, 80):
            for region in ('screen', 'active', 'history'):
                for emit in ('plain', 'vt', 'html'):
                    data = replay.report(binary, corpus, width, region, emit)
                    yield f'{corpus.stem}/{width}/{region}/{emit}', [data[key] for key in replay.FIELDS]


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def generators(binary):
    tool = binary.with_name('ghostty-gen')

    def generate(*args, records=128, fails=False):
        process = subprocess.run([tool, *args, f'--records={records}'], capture_output=True, timeout=30)
        check(process.returncode == int(fails), f'generator {args}: {process.stderr!r}')
        return process.stdout

    for arguments, digest in json.loads(BASELINE.with_name('generator.json').read_text()):
        data = generate(*arguments.split(), records=2048)
        check(hashlib.sha256(data[:65536]).hexdigest() == digest, f'seeded corpus changed: {arguments}')
    ascii_lines = generate('+ascii', '--seed=1', '--line-min=5', '--line-max=20').split(b'\r\n')
    check(len(ascii_lines) == 129 and all(5 <= len(row) <= 20 for row in ascii_lines[:-1]), 'ASCII lengths')
    check(len(generate('+ascii', '--seed=1', records=2)) == 2048, 'raw ASCII length')
    check(generate('+utf8', '--seed=42').decode('utf8'), 'valid UTF-8')
    generate('+styled', '--run-min=0', fails=True)
    generate('+utf8', '--invalid-rate=2', fails=True)
    generate('+styled', '--weight-one=0', fails=True)
    generate('+osc', '--p-valid=-1', fails=True)
    kitty = generate('+kitty', '--seed=2', '--data-len=67')
    check(len(re.findall(rb'\x1b_Ga=t,f=100,i=\d+;[a-zA-Z0-9+/]{64}\x1b\\', kitty)) == 128, 'Kitty packets')
    for rate in (0, 0.5, 1):
        args = ('+osc', '--seed=17', f'--p-valid={rate}')
        raw = generate(*args)
        packed = generate(*args, '--style=parser')
        packets = []
        while packed:
            size = int.from_bytes(packed[:8], 'little')
            check(0 < size <= 1021 and size + 8 <= len(packed), 'invalid OSC length')
            packets.append(b'\x1b]' + packed[8:8 + size] + b'\x07')
            packed = packed[8 + size:]
        check(len(packets) == 128 and b''.join(packets) == raw, 'OSC packet framing')
    print('PASS: five native generators, including 5 x 64 KiB seeded byte comparisons')


def screen(run, generator):
    def capture(mode, *args, data=b'\x1b[Hhttps://a.io '):
        log = run('screen-clone', '--mode=' + mode, '--terminal-rows=4', '--terminal-cols=20', '--data=-', *args, data=data)
        return {key: int(value) for key, value in re.findall(r'(\w+)=(\d+)', log)}

    for mode, expected in [('accessibility', 100), ('accessibility-reuse', 1)]:
        metrics = capture(mode)
        check(metrics['bytes'] == 31 and metrics['captures'] == expected, metrics)
    for mode, expected in [('links', 0), ('links-cached', 1)]:
        metrics = capture(mode)
        check(metrics['highlighted_cells'] == 14400 and metrics['rebuilds'] == expected, metrics)
    for mode, rows in [('fresh', 8000), ('reuse', 8000), ('incremental', 0), ('partial', 2000), ('partial-full', 8000)]:
        metrics = capture('hold-' + mode)
        checksum = 240000 if mode.startswith('partial') else 208000
        check(metrics['copied_rows'] == rows and metrics['checksum'] == checksum and metrics['captures'] == 2000, metrics)
    # Replacing a wide glyph repairs its second cell. Moving from row two
    # invalidates the old cursor row once, but must not invalidate all rows.
    second = '\x1b[2H\x1b[31me\u0301界'
    for suffix, rows in [('', 10), (second, 11), (second + '\x1b[H', 10)]:
        metrics = capture('hold-partial', '--iterations=10', data=('\x1b[H界' + suffix).encode())
        check(metrics['copied_rows'] == rows and metrics['checksum'] == 1200, metrics)
    styled = subprocess.check_output([generator, '+styled', '--seed=64', '--records=5000',
                                      '--style-rate=0.5', '--weight-three=1'], timeout=30)
    log = run('screen-clone', '--mode=hold-partial', '--data=-', data=styled)
    check('checksum=240000 ' in log and 'copied_rows=2001' in log.split(), log)
    image = b'\x1b_Ga=T,f=32,s=1,v=1,i=1;/////w==\x1b\\'
    metrics = capture('hold-incremental', '--iterations=5', data=image)
    check(metrics['images'] == 1 and metrics['pixel_bytes'] == 4, metrics)
    for mode, rows in [('render', 40), ('render-locked', 40), ('render-clean', 0), ('render-partial', 10)]:
        metrics = capture(mode, '--iterations=10')
        check(metrics['copied_rows'] == rows, metrics)
    check(capture('clone', '--iterations=3')['copied_bytes'] > 0, 'page clone')
    check(capture('noop', '--iterations=3')['copied_bytes'] == 0, 'noop')


def contracts(binary, directory):
    def run(action, *arguments, failure=False, data=b''):
        proc = subprocess.run([binary, '+' + action, *arguments], input=data, capture_output=True, timeout=60)
        log = (proc.stdout + proc.stderr).decode(errors='replace')
        check(proc.returncode == (1 if failure else 0), f'{action} failed {arguments}\n{log}')
        return log

    text = 'aĀ㐀⸺🇦一豈𠀀𰀀'.encode()
    for mode in ('table', 'simd', 'wcwidth', 'noop'):
        result = run('codepoint-width', '--mode=' + mode, '--data=-', data=text)
        check('scalars=9 ' in result, result)
        if mode in ('table', 'simd'):
            check('result=16 ' in result, result)
            for char, expected_width in zip(text.decode(), (1, 1, 2, 2, 2, 2, 2, 2, 2)):
                single = run('codepoint-width', '--mode=' + mode, '--data=-', data=char.encode())
                check(f'result={expected_width} ' in single, single)
    result = run('grapheme-break', '--data=-', data='ae\u0301界'.encode())
    check('scalars=4 result=3 ' in result, result)
    for mode in ('table', 'uucode'):
        result = run('is-symbol', '--mode=' + mode, '--data=-', data='→Ⓐ☀✂\ue001🎉🚀A中'.encode())
        check('result=7 ' in result, result)
    for mode in ('lookup', 'churn'):
        for size in (64, 4096):
            result = run('hyperlink-map', '--mode=' + mode, f'--entries={size}', '--loops=3')
            check(f'entries={size} ' in result, result)
    run('hyperlink-map', '--entries=17', failure=True)
    apc = b'\x1b_Ga=q,i=1,s=1,v=1;AAAA\x1b\\\x1b_unknown\x1b\\'
    result = run('apc-parser', '--data=-', data=apc)
    check('records=2 commands=1' in result, result)
    osc = [b'0;hello', b'8;;https://example.test', b'4;2;#112233']
    result = run('osc-parser', '--data=-', data=b''.join(len(row).to_bytes(8, 'little') + row for row in osc))
    check('records=3 ' in result, result)
    run('osc-parser', '--data=-', failure=True, data=(4097).to_bytes(8, 'little'))
    content = b'\x1b[32mtext\x1b[0m\r\n' * 1500
    for action in ('terminal-parser', 'terminal-stream'):
        result = run(action, '--data=-', data=content)
        check(f'bytes={len(content)} ' in result, result)
    run('terminal-formatter', '--mode=roundtrip', '--data=-', data=b'first\r\nsecond')
    run('terminal-formatter', '--mode=format', '--loops=2', '--data=-', '--pin-map=true', data=content)
    for name in ('split-utf8', 'split-csi', 'split-osc', 'styled-history'):
        path = directory / f'{name}.vt'
        args = ['--mode=report', '--pin-map=true', '--emit=vt', f'--data={path}']
        expected = run('terminal-formatter', *args)
        for chunk in (1, 7, 65536):
            check(run('terminal-formatter', *args, f'--chunk={chunk}') == expected, f'Fragmented stream mismatch {name} {chunk}')
    reflow = directory / 'reflow.vt'
    subprocess.run([sys.executable, ROOT / 'scripts/benchmark-reflow.py', '--generate', f'--corpus={reflow}',
                    '--corpus-lines=600'], check=True, capture_output=True)
    for case, reference in json.loads(BASELINE.with_name('resize.json').read_text()).items():
        kind, cold = case.split('-')
        extra = ['--fill-lines=256'] if kind == 'random' else ['--fill-lines=0', f'--data={reflow}']
        result = run('terminal-resize', '--report=true', '--cold=' + cold, *extra,
                     '--terminal-cols=215', '--terminal-rows=4', '--scrollback-bytes=1000000')
        cycles = 0
        memory = {}
        for line in result.splitlines():
            values = {key: int(value) for key, value in re.findall(r'(\w+)=(\d+)', line)}
            if line.startswith('terminal-resize cycle='):
                check(values.pop('cycle') == cycles and values.pop('resize_ns') > 0, line)
                check(values == reference['first' if cycles == 0 else 'later'], f'{case} {line}')
                cycles += 1
            elif line.startswith('terminal-resize memory='):
                memory[line.split()[1].split('=')[1]] = values
        check(cycles == 25 and memory == reference['memory'], result)
    print('PASS: 100 resize cycles across generated and file inputs with hot and cold history')
    run('terminal-resize', '--cold=true', '--fill-lines=0', failure=True)
    results = [run('scrollback-compression', '--mode=' + mode, '--data=-', data=content)
               for mode in ('compress', 'incremental', 'report')]
    check(len(set(results)) == 1 and 'compressed=0 ' not in results[0], str(results))
    restored = run('scrollback-compression', '--mode=restore', '--data=-', data=content)
    check('restored=0 ' not in restored, restored)
    run('page-compression', '--mode=decompress', '--page-size=1024', '--data=-', data=content)
    stored = run('page-compression', '--mode=store', '--retained-pages=3', '--page-size=1024', '--data=-', data=content)
    check('retained=3 ' in stored, stored)
    fixture = directory / 'bounded.bin'
    with fixture.open('wb') as stream:
        stream.truncate(64 * 1024 * 1024)
        run('page-compression', '--mode=noop', f'--data={fixture}')
        stream.truncate(64 * 1024 * 1024 + 1)
        log = run('page-compression', '--mode=noop', f'--data={fixture}', failure=True)
        check('Input exceeds 67108864 bytes' in log, log)
    for mode in ('accessibility', 'accessibility-reuse'):
        for budget, size in [([], 58118), (['--scrollback-bytes=10000000'], 107828)]:
            result = run('screen-clone', '--mode=' + mode, '--terminal-rows=16', '--terminal-cols=37',
                         f'--data={directory / "styled-history.vt"}', *budget)
            check(f'bytes={size}' in result.split(), result)
    screen(run, binary.with_name('ghostty-gen'))
    print('PASS: all 13 native benchmark commands, fragmented streams, roundtrip, cold history and LZ4')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('binary', type=Path)
    args = parser.parse_args()
    expected = json.loads(BASELINE.read_text())
    with tempfile.TemporaryDirectory() as work:
        directory = Path(work)
        actual = dict(reports(args.binary.resolve(), directory))
        changes = [key for key in sorted(set(actual) | set(expected)) if actual.get(key) != expected.get(key)]
        for key in changes[:15]:
            print(key, expected.get(key), '->', actual.get(key))
        check(not changes, f'{len(changes)} reports differ from the reference')
        print(f'PASS: {len(actual)} terminal replay reports for {", ".join(replay.FIELDS)}')
        contracts(args.binary.resolve(), directory)
        generators(args.binary.resolve())
