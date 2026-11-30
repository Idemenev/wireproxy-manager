#!/usr/bin/env python3
"""Аудит обращений к переменным окружения в сборке программы на Go.

Читает исходники только тех пакетов и файлов, которые входят в сборку
(`go list -deps`), и ищет чтение окружения. Ничего не изменяет.
Запуск: python3 -I envaudit.py <каталог исходников> <пакет>

Аудит не видит переменные, которые читает не код на Go: динамический
загрузчик и системные библиотеки macOS.
"""
import collections
import json
import os
import re
import subprocess
import sys

SRC, PKG = sys.argv[1], sys.argv[2]

CALL = re.compile(r"(?<![\w])(?:Getenv|LookupEnv|gogetenv|getEnvAny)\(([^)]*)\)")
LITERAL = re.compile(r'"([A-Za-z_][A-Za-z0-9_]*)"')
WHOLE = re.compile(r"\b(?:os|syscall)\.Environ\(\)|\bos\.ExpandEnv\(|\bos\.Expand\(|\bgoenvs\(")
GODEBUG = re.compile(r'\bgodebug\.New\("#?([a-z0-9]+)"\)')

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


names = collections.defaultdict(lambda: collections.defaultdict(set))
computed = collections.defaultdict(set)
whole = collections.defaultdict(set)
godebug = set()
for pkg in packages:
    for name in pkg.get("GoFiles") or []:
        with open(os.path.join(pkg["Dir"], name), encoding="utf-8", errors="replace") as source:
            for line in source:
                code = line.split("//")[0]
                for arguments in CALL.findall(code):
                    found = LITERAL.findall(arguments)
                    for variable in found:
                        names[group(pkg)][variable].add(pkg["ImportPath"])
                    if not found:
                        computed[group(pkg)].add(pkg["ImportPath"])
                if WHOLE.search(code):
                    whole[group(pkg)].add(pkg["ImportPath"])
                godebug.update(GODEBUG.findall(code))

print("\n== Переменные, имя которых записано в исходнике ==")
for module in sorted(names):
    print(f"{module}:")
    for variable in sorted(names[module]):
        print(f"  {variable}: {', '.join(sorted(names[module][variable]))}")

print("\n== Чтение переменной, имя которой вычисляется ==")
for module in sorted(computed):
    print(f"{module}: {', '.join(sorted(computed[module]))}")

print("\n== Чтение или передача всего окружения ==")
for module in sorted(whole):
    print(f"{module}: {', '.join(sorted(whole[module]))}")

print(f"\n== Настройки GODEBUG, объявленные пакетами сборки: {len(godebug)} ==")
print(", ".join(sorted(godebug)))
