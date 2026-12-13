#!/usr/bin/env python3
"""Compare terminal output and formatter source-coordinate maps for identical VT inputs."""
import argparse
import re
import subprocess
import tempfile
from pathlib import Path

FIELDS = ("rows", "cols", "out_bytes", "pin_bytes", "out_hash", "pin_hash")


def report(binary, corpus, columns, region, emit):
    command = [str(binary), "+terminal-formatter", "--mode=report", "--loops=1",
               "--pin-map=true", f"--terminal-cols={columns}", f"--region={region}",
               f"--emit={emit}", f"--data={corpus}"]
    run = subprocess.run(command, capture_output=True, text=True)
    log = run.stdout + run.stderr
    if run.returncode:
        raise SystemExit(f"{binary} exited {run.returncode}\n{log}")
    lines = [line for line in log.splitlines() if line.startswith("terminal-formatter ")]
    if len(lines) != 1:
        raise SystemExit(f"Expected one terminal-formatter report from {binary}\n{log}")
    values = dict(re.findall(r"(\w+)=(\w+)", lines[0]))
    if any(key not in values for key in FIELDS):
        raise SystemExit(f"Incomplete report from {binary}\n{lines[0]}")
    return {key: values[key] for key in FIELDS}


def standard_corpora(directory):
    linked = "\x1b]8;id=ref;https://example.test/ref\x1b\\界e\u0301\x1b]8;;\x1b\\"
    # Place a wide cell at each tested right margin and edit inside the wrapped line.
    margins = "".join("x" * (width - 1) + linked + "\x1b[1D\x1b[@!\r\n" for width in (37, 80))
    alternate = "primary-before\x1b[?1049h\x1b[2J\x1b[Htop\x1b[2;5r\x1b[5;1Hbottom\n" + linked
    streams = {
        "wide-cell-edits": margins,
        "alternate-active": alternate,
        "primary-restored": alternate + "\x1b[?1049l\r\nprimary-after",
        "styled-history": "".join(f"\x1b[32m{row:04d}\x1b[0m {linked} " + "正文 " * (row % 23) + "\r\n"
                                  for row in range(1200)),
    }
    paths = []
    for name, stream in streams.items():
        path = directory / (name + ".vt")
        path.write_bytes(stream.encode("utf-8"))
        paths.append(path)
    return paths


def compare(baseline, candidate, paths):
    failures = checks = 0
    for path in paths:
        corpus = path.resolve(strict=True)
        for columns in (37, 80):
            for region in ("screen", "active", "history"):
                for emit in ("plain", "vt"):
                    before = report(baseline, corpus, columns, region, emit)
                    after = report(candidate, corpus, columns, region, emit)
                    checks += 1
                    if before != after:
                        failures += 1
                        changes = ", ".join(f"{key} {before[key]} -> {after[key]}"
                                            for key in FIELDS if before[key] != after[key])
                        print(f"{path.name} cols={columns} region={region} emit={emit}: {changes}", flush=True)
    print(f"Terminal replay: {checks - failures}/{checks} matched")
    return int(failures != 0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="saved ghostty-bench from before migration")
    parser.add_argument("candidate", type=Path, help="ghostty-bench built from the candidate source")
    parser.add_argument("corpus", type=Path, nargs="*", help="VT input files (default: built-in terminal cases)")
    args = parser.parse_args()
    baseline, candidate = args.baseline.resolve(), args.candidate.resolve()
    if baseline.samefile(candidate):
        parser.error("the two benchmarks must be distinct files")
    if args.corpus:
        return compare(baseline, candidate, args.corpus)
    with tempfile.TemporaryDirectory(prefix="mistty-replay-") as directory:
        return compare(baseline, candidate, standard_corpora(Path(directory)))


if __name__ == "__main__":
    raise SystemExit(main())
