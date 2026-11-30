#!/usr/bin/env python3
"""Аудит мест, откуда программа на Go может писать в stdout и stderr.

Читает исходники только тех пакетов и файлов, которые входят в сборку
(`go list -deps`), и ищет обращения к приёмникам вывода. Ничего не изменяет.
Запуск: python3 -I audit.py <каталог исходников> <пакет> [подробно]
"""
import collections
import json
import os
import re
import subprocess
import sys

SRC, PKG = sys.argv[1], sys.argv[2]
DETAIL = len(sys.argv) > 3

PATTERNS = [
    ("os.Stdout/os.Stderr", re.compile(r"\bos\.(Stdout|Stderr)\b")),
    ("fmt.Print*", re.compile(r"\bfmt\.Print(f|ln)?\(")),
    ("builtin print/println", re.compile(r"(?<![\w.])(print|println)\(")),
    ("std log call", re.compile(r"\blog\.(Print|Printf|Println|Fatal|Fatalf|Fatalln|Panic|Panicf|Panicln|Output)\(")),
    ("std log setup", re.compile(r"\blog\.(New|SetOutput|SetFlags|SetPrefix|Default|Writer)\(")),
    ("gvisor log call", re.compile(r"\blog\.(Infof|Warningf|Debugf|Traceback|TracebackAll)\(")),
    ("tunnel logger call", re.compile(r"(?<!fmt)\.(Verbosef|Errorf)\(")),
    ("raw write to fd", re.compile(r"\b(syscall|unix)\.Write\(|\bos\.NewFile\(")),
    ("panic(", re.compile(r"(?<![\w.])panic\(")),
]

env = dict(os.environ, GOFLAGS="-mod=readonly", GOPROXY="off", GOTOOLCHAIN="local",
           GOOS="darwin", GOARCH="arm64")
out = subprocess.run(["go", "list", "-deps", "-json=ImportPath,Dir,Standard,GoFiles,Module", PKG],
                     cwd=SRC, env=env, capture_output=True, text=True, check=True).stdout
packages, decoder, pos = [], json.JSONDecoder(), 0
while pos < len(out):
    while pos < len(out) and out[pos].isspace():
        pos += 1
    if pos >= len(out):
        break
    obj, pos = decoder.raw_decode(out, pos)
    packages.append(obj)

print(f"go: {subprocess.run(['go', 'version'], capture_output=True, text=True).stdout.strip()}")
print(f"packages in the build: {len(packages)} "
      f"({sum(1 for p in packages if p.get('Standard'))} standard library)")


def group(pkg):
    if pkg.get("Standard"):
        return "standard library"
    return (pkg.get("Module") or {}).get("Path", pkg["ImportPath"])


totals = collections.defaultdict(collections.Counter)
by_package = collections.defaultdict(collections.Counter)
details = collections.defaultdict(list)
for pkg in packages:
    for name in pkg.get("GoFiles") or []:
        path = os.path.join(pkg["Dir"], name)
        with open(path, encoding="utf-8", errors="replace") as source:
            text = source.read()
        std_log = bool(re.search(r'^\s*(?:\w+\s+)?"log"\s*$', text, re.M))
        gvisor_log = "gvisor.dev/gvisor/pkg/log" in text
        for number, line in enumerate(text.split("\n"), 1):
            code = line.split("//")[0]
            if not code.strip():
                continue
            for label, pattern in PATTERNS:
                if label.startswith("std log") and not std_log:
                    continue
                if label == "gvisor log call" and not gvisor_log:
                    continue
                if label == "tunnel logger call" and "amneziawg-go" not in pkg["ImportPath"]:
                    continue
                if pattern.search(code):
                    totals[group(pkg)][label] += 1
                    by_package[pkg["ImportPath"]][label] += 1
                    details[(pkg["ImportPath"], label)].append(f"{name}:{number}: {code.strip()[:150]}")

labels = [label for label, _ in PATTERNS]
print("\n== Число мест по модулям ==")
print("module | " + " | ".join(labels))
for module in sorted(totals):
    print(module + " | " + " | ".join(str(totals[module][label]) for label in labels))

print("\n== Пакеты с вызовами, кроме panic( ==")
for path in sorted(by_package):
    counts = {k: v for k, v in by_package[path].items() if k != "panic("}
    if counts:
        print(f"{path}: " + ", ".join(f"{k} {v}" for k, v in sorted(counts.items())))

if DETAIL:
    print("\n== Места вне стандартной библиотеки, кроме panic( и вызовов журнала туннеля ==")
    std = {p["ImportPath"] for p in packages if p.get("Standard")}
    for (path, label), lines in sorted(details.items()):
        if path in std or label in ("panic(", "tunnel logger call"):
            continue
        print(f"\n{path} — {label}")
        for line in lines:
            print("  " + line)
    print("\n== Стандартная библиотека: os.Stdout/os.Stderr, fmt.Print*, журнал ==")
    for (path, label), lines in sorted(details.items()):
        if path not in std or label in ("panic(", "builtin print/println"):
            continue
        print(f"\n{path} — {label}")
        for line in lines[:12]:
            print("  " + line)
        if len(lines) > 12:
            print(f"  … and {len(lines) - 12} more")
