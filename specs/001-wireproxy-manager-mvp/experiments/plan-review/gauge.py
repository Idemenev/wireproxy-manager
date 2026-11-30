#!/usr/bin/env python3
"""Эксперименты к замечанию M-05: источники измерений и независимая
контрольная нагрузка. Минимальная изолированная программа.
Запуск: python3 -I gauge.py <gauge>
"""
import re
import subprocess
import sys
import time

TOOL = sys.argv[1]


def tool(*args):
    return subprocess.run([TOOL, *map(str, args)], capture_output=True, text=True).stdout.strip()


print("G1. Счётчик максимума physical footprint за время жизни процесса")
print(tool("peak"))

print("G2. Контрольная нагрузка известной величины и значение по proc_pid_rusage за 5 секунд")
LOAD = ("import time,sys\nbusy=float(sys.argv[1])\nwhile True:\n"
        "    t=time.perf_counter()\n    while time.perf_counter()-t<0.1*busy: pass\n    time.sleep(0.1*(1-busy))\n")
for share in (0.0, 0.5, 1.0):
    child = subprocess.Popen([sys.executable, "-I", "-c", LOAD, str(share)])
    time.sleep(0.5)
    print(f"  load {int(share * 100)}% of one core: measured {tool('cpu', child.pid, 5)}%")
    child.kill()
    child.wait()

print("G3. Память и время работы: proc_pid_rusage и системные утилиты")
HOLD = "import time\nblock = bytearray(150 * 1024 * 1024)\nfor i in range(0, len(block), 4096): block[i] = 1\ntime.sleep(60)\n"
child = subprocess.Popen([sys.executable, "-I", "-c", HOLD])
time.sleep(4)
footprint = int(tool("mem", child.pid)) / 1048576
top = subprocess.run(["top", "-l", "1", "-pid", str(child.pid), "-stats", "mem"], capture_output=True, text=True).stdout
value = re.findall(r"^(\d+)([KMG])", top.strip().split("\n")[-1])
shown = int(value[0][0]) * {"K": 1 / 1024, "M": 1, "G": 1024}[value[0][1]] if value else float("nan")
print(f"  process holding 150 MB: proc_pid_rusage {footprint:.0f} MB, top {shown:.0f} MB, "
      f"difference {abs(footprint - shown) / shown * 100:.1f}%")
etime = subprocess.run(["ps", "-o", "etime=", "-p", str(child.pid)], capture_output=True, text=True).stdout.strip()
minutes, secs = etime.split(":")[-2:]
print(f"  uptime: from the process start time {float(tool('start', child.pid)):.1f} s, ps etime {int(minutes) * 60 + int(secs)} s")
child.kill()
child.wait()
