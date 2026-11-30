#!/usr/bin/env python3
"""Эксперименты к замечанию C-02: сигнал конкретному экземпляру процесса и
опознание процесса после сбоя запустившего его приложения.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Запуск: python3 -I identity.py <sigtool> <logchild> [sigtool с hardened runtime]
Все процессы — тестовые; посторонние процессы не затрагиваются.
"""
import os
import signal
import subprocess
import sys
import time
import uuid

TOOL, CHILD = sys.argv[1], sys.argv[2]
HARDENED = sys.argv[3] if len(sys.argv) > 3 else ""


def case(title):
    print(f"\n== {title} ==")


def tool(*args, binary=None):
    return subprocess.run([binary or TOOL, *map(str, args)], capture_output=True, text=True).stdout.strip()


def orphan(marker):
    """Запускает тестовую программу так, что её родителем становится PID 1."""
    out = subprocess.run(["/bin/sh", "-c", f'WPM_TOKEN={marker} "{CHILD}" -mode steady -n 0 -interval 50ms '
                          f'>/dev/null 2>&1 </dev/null & echo $!'], capture_output=True, text=True).stdout
    pid = int(out)
    time.sleep(0.3)
    return pid


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def parent_of(pid):
    return subprocess.run(["ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()


print(f"python {sys.version.split()[0]}")

case("S1. Дочерний процесс Foundation.Process: токен, сигнал с неверной и верной версией PID")
print(tool("child", CHILD))

case("S2. Процесс, переживший запустивший его процесс (родитель — PID 1)")
marker = str(uuid.uuid4())
pid = orphan(marker)
token = tool("token", pid).split()
print(f"pid {pid}, parent pid {parent_of(pid)}; token: pid {token[5]}, pid version {token[7]}")
print(f"environment marker read back: {'matches' if tool('env', pid, 'WPM_TOKEN') == marker else 'does not match'}")
wrong = token[:7] + [str(int(token[7]) + 1)]
print(f"signal 0 (existence check) with the right token: {tool('signal', *token, 0)}; "
      f"with a wrong pid version: {tool('signal', *wrong, 0)}")
print(f"signal 15 with a wrong pid version: {tool('signal', *wrong, 15)}; process alive: {alive(pid)}")
print(f"signal 15 with the right token: {tool('signal', *token, 15)}")
time.sleep(0.3)
print(f"process alive after that: {alive(pid)}; signal 0 with the old token: {tool('signal', *token, 0)}")

case("S7. Программа заменяет себя другой (exec): PID тот же, версия PID другая")
shell = subprocess.Popen(["/bin/sh", "-c", f'sleep 1; exec "{CHILD}" -mode steady -n 0 -interval 50ms'],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(0.3)
before = tool("token", shell.pid).split()
time.sleep(1.5)
after = tool("token", shell.pid).split()
print(f"pid {before[5]} → {after[5]}; pid version {before[7]} → {after[7]}; "
      f"signal 0 with the token taken before exec: {tool('signal', *before, 0)}")
shell.kill()
shell.wait()

case("S3. Поиск процесса по маркеру в окружении среди всех процессов")
marker = str(uuid.uuid4())
pid = orphan(marker)
print(f"started pid {pid}; scan: {tool('scan', 'WPM_TOKEN', marker)}")
print(f"scan for a marker nobody has: {tool('scan', 'WPM_TOKEN', str(uuid.uuid4()))}")
print(f"candidates for the search: {tool('candidates', CHILD)}")
os.kill(pid, signal.SIGKILL)

case("S4. Процессы, к которым доступа быть не должно")
print(f"launchd (pid 1, другой пользователь): token → {tool('token', 1)[:70]}; env → {tool('env', 1, 'PATH')[:60]}")
sleeper = subprocess.Popen(["/bin/sleep", "30"])
time.sleep(0.2)
print(f"системная программа /bin/sleep того же пользователя: token → {tool('token', sleeper.pid)[:70]}")
sleeper.kill()
sleeper.wait()

if HARDENED:
    case("S5. Тот же инструмент, подписанный с hardened runtime")
    pid = orphan(str(uuid.uuid4()))
    token = tool("token", pid, binary=HARDENED).split()
    print(f"token: {'obtained, pid version ' + token[7] if len(token) == 8 else ' '.join(token)}")
    if len(token) == 8:
        print(f"signal 15 with the right token: {tool('signal', *token, 15, binary=HARDENED)}")
        time.sleep(0.3)
    print(f"process alive after that: {alive(pid)}")
    if alive(pid):
        os.kill(pid, signal.SIGKILL)

case("S6. Настоящее повторное использование PID")
victim = orphan(str(uuid.uuid4()))
old = tool("token", victim).split()
print(f"first process: pid {victim}, pid version {old[7]}")
os.kill(victim, signal.SIGKILL)
while alive(victim):
    time.sleep(0.01)
started = time.time()
forks, newcomer, seen = 0, None, []
while forks < 400000 and time.time() - started < 240:
    pid = os.fork()
    if pid == 0:
        if os.getpid() == victim:
            os.execv("/bin/sleep", ["sleep", "120"])   # «посторонний» процесс с тем же PID
        os._exit(0)
    forks += 1
    if len(seen) < 3:
        seen.append(pid)
    if pid == victim:
        newcomer = pid
        break
    os.waitpid(pid, 0)
print(f"process creations until the pid came back: {forks} in {time.time() - started:.0f} s; "
      f"first pids handed out: {seen}")
if newcomer is None:
    print("the pid was not reused within the limit; the rest of the case is skipped")
else:
    time.sleep(0.3)
    command = subprocess.run(["ps", "-o", "comm=", "-p", str(newcomer)], capture_output=True, text=True).stdout.strip()
    print(f"pid {newcomer} now belongs to another program: {command}")
    print(f"ordinary kill with signal 0 reaches it: {alive(newcomer)}")
    print(f"signal 9 with the token of the first process: {tool('signal', *old, 9)}")
    time.sleep(0.2)
    try:
        finished, _ = os.waitpid(newcomer, os.WNOHANG)
    except ChildProcessError:
        finished = -1
    print(f"the other program is still running: {finished == 0}")
    os.kill(newcomer, signal.SIGKILL)
    os.waitpid(newcomer, 0)
