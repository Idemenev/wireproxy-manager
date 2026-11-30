#!/usr/bin/env python3
"""Подсчёт шаблонов сообщений журналов в сборке: сколько мест вызова и какие
у них параметры. Нужен для оценки подхода «публиковать только известные
шаблоны». Ничего не изменяет.
Запуск: python3 -I templates.py <каталог исходников> <пакет>
"""
import collections
import json
import os
import re
import subprocess
import sys

SRC, PKG = sys.argv[1], sys.argv[2]
env = dict(os.environ, GOFLAGS="-mod=readonly", GOPROXY="off", GOTOOLCHAIN="local",
           GOOS="darwin", GOARCH="arm64")
out = subprocess.run(["go", "list", "-deps", "-json=ImportPath,Dir,Standard,GoFiles", PKG],
                     cwd=SRC, env=env, capture_output=True, text=True, check=True).stdout
packages, decoder, pos = [], json.JSONDecoder(), 0
while pos < len(out):
    while pos < len(out) and out[pos].isspace():
        pos += 1
    if pos >= len(out):
        break
    obj, pos = decoder.raw_decode(out, pos)
    packages.append(obj)

GROUPS = [
    ("wireproxy: стандартный журнал", "bropines/awg-wireproxy",
     re.compile(r"\blog\.(Printf|Println|Print|Fatalf|Fatalln|Fatal)\((.*)")),
    ("wireproxy: журнал ошибок", "bropines/awg-wireproxy",
     re.compile(r"\berrorLogger\.(Printf|Println|Print)\((.*)")),
    ("туннель amneziawg-go", "amneziawg-go",
     re.compile(r"(?<!fmt)\.(Verbosef|Errorf)\((.*)")),
    ("gVisor", "gvisor.dev/gvisor",
     re.compile(r"\blog\.(Infof|Warningf|Debugf)\((.*)")),
]
FREE = re.compile(r"%[+#]?[svqw]")
TYPED = re.compile(r"%[-+# 0-9.]*[dxXtcUfgeob]")

stats = collections.defaultdict(collections.Counter)
samples = collections.defaultdict(list)
for pkg in packages:
    if pkg.get("Standard"):
        continue
    for name in pkg.get("GoFiles") or []:
        if "admin" in name:
            continue  # режим веб-панели приложение не включает
        with open(os.path.join(pkg["Dir"], name), encoding="utf-8", errors="replace") as source:
            for line in source:
                code = line.split("//")[0]
                for label, where, pattern in GROUPS:
                    if where not in pkg["ImportPath"]:
                        continue
                    match = pattern.search(code)
                    if not match:
                        continue
                    literal = re.match(r'\s*"((?:[^"\\]|\\.)*)"', match.group(2))
                    if not literal:
                        kind = "без строки формата (значение целиком)"
                    elif FREE.search(literal.group(1)):
                        kind = "со свободным текстом (%s, %v, %q, %w)"
                    elif TYPED.search(literal.group(1)):
                        kind = "только с числами и флагами"
                    else:
                        kind = "постоянный текст"
                    stats[label][kind] += 1
                    if len(samples[(label, kind)]) < 3:
                        samples[(label, kind)].append(code.strip()[:110])

total = 0
for label, _, _ in GROUPS:
    count = sum(stats[label].values())
    total += count
    print(f"\n{label}: {count} мест вызова")
    for kind, n in stats[label].most_common():
        print(f"  {kind}: {n}")
        for sample in samples[(label, kind)]:
            print(f"      {sample}")
print(f"\nвсего мест вызова: {total}")
