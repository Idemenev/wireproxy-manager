#!/usr/bin/env python3
"""Эксперименты к замечанию M-01: можно ли получить учётные данные прокси
работающего экземпляра из его собственного окружения.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Запуск: python3 -I recover.py <wireproxy> <sigtool>

Конфигурация искусственная: ключи случайные, собеседник — 127.0.0.1:9; туннель
не поднимается. Бинарник слушает только на loopback. Наружу соединений нет:
проверка пароля — согласование SOCKS5 с локальным прокси.
"""
import base64
import os
import signal
import socket
import subprocess
import sys
import time

REF, TOOL = sys.argv[1], sys.argv[2]
PORT = 25361


def key():
    return base64.b64encode(os.urandom(32)).decode()


def socks_auth(user, password):
    with socket.create_connection(("127.0.0.1", PORT), timeout=3) as s:
        s.sendall(b"\x05\x01\x02")
        if s.recv(2) != b"\x05\x02":
            return "no password method"
        s.sendall(bytes([1, len(user)]) + user + bytes([len(password)]) + password)
        return "accepted" if s.recv(2) == b"\x01\x00" else "rejected"


def read_env(pid, name):
    return subprocess.run([TOOL, "env", str(pid), name], capture_output=True, text=True).stdout.rstrip("\n")


user, password = "probe-user", os.urandom(9).hex()
config = (f"[Interface]\nAddress = 10.200.200.2/32\nPrivateKey = {key()}\n\n"
          f"[Peer]\nPublicKey = {key()}\nEndpoint = 127.0.0.1:9\nAllowedIPs = 0.0.0.0/0\n\n"
          f"[Socks5]\nBindAddress = 127.0.0.1:{PORT}\n"
          "Username = $WIREPROXY_MANAGER_ENV_1\nPassword = $WIREPROXY_MANAGER_ENV_2\n")
environment = {"WIREPROXY_MANAGER_TOKEN": os.urandom(16).hex(),
               "WIREPROXY_MANAGER_ENV_1": user, "WIREPROXY_MANAGER_ENV_2": password}

# Процесс запускает посредник, который сразу завершается: родителем становится
# PID 1, как после аварийного завершения приложения.
launcher = ("import subprocess,sys\n"
            "p = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,"
            " stderr=subprocess.DEVNULL, start_new_session=True)\n"
            "p.stdin.write(sys.stdin.buffer.read()); p.stdin.close(); print(p.pid)\n")
out = subprocess.run([sys.executable, "-I", "-c", launcher, REF, "-s", "-c", "/dev/stdin"],
                     input=config.encode(), capture_output=True, env=environment)
pid = int(out.stdout)
try:
    time.sleep(1.5)
    parent = subprocess.run(["ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    print(f"U1. process is running, parent pid: {parent}")
    got_user, got_password = read_env(pid, "WIREPROXY_MANAGER_ENV_1"), read_env(pid, "WIREPROXY_MANAGER_ENV_2")
    print(f"U2. values read from the process environment equal the values passed: "
          f"user {got_user == user}, password {got_password == password}")
    print(f"U3. proxy with the values read from the process: {socks_auth(got_user.encode(), got_password.encode())}")
    print(f"U4. proxy with a different password, as if taken from a changed configuration: "
          f"{socks_auth(user.encode(), b'changed-password')}")
    print(f"U5. variable that was not passed: {read_env(pid, 'WIREPROXY_MANAGER_ENV_3')[:60]}")
    args = subprocess.run(["ps", "-o", "args=", "-p", str(pid)], capture_output=True, text=True).stdout
    print(f"U6. password in the process arguments: {password in args}")
finally:
    os.kill(pid, signal.SIGINT)
    time.sleep(0.5)
    alive = subprocess.run(["ps", "-p", str(pid)], capture_output=True).returncode == 0
    if alive:
        os.kill(pid, signal.SIGKILL)
    print(f"leftover test process: {'killed' if alive else 'none'}")
