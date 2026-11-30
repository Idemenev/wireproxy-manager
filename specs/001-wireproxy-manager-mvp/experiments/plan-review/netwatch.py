#!/usr/bin/env python3
"""Эксперименты к замечанию M-03: виден ли без прав администратора обмен
процесса через внешние интерфейсы, включая кратковременные соединения.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Запуск: python3 -I netwatch.py

В Интернет программа не обращается. Контрольный случай W3 отправляет пять
датаграмм по одному байту на порт 9 шлюза по умолчанию: они не покидают
локальную сеть.
"""
import socket
import subprocess
import sys
import threading
import time

server = socket.socket()
server.bind(("127.0.0.1", 0))
server.listen(8)
PORT = server.getsockname()[1]


def accept():
    while True:
        connection, _ = server.accept()
        connection.recv(16)
        connection.sendall(b"ok")
        connection.close()


threading.Thread(target=accept, daemon=True).start()

LOCAL = (f"import socket,time\ntime.sleep(2)\nfor i in range(5):\n"
         f"    s=socket.create_connection(('127.0.0.1',{PORT})); s.sendall(b'x'*10); s.recv(2); s.close(); time.sleep(0.3)\n"
         "time.sleep(2)\n")
gateway = [line.split()[-1] for line in subprocess.run(["route", "-n", "get", "default"], capture_output=True,
                                                        text=True).stdout.split("\n") if "gateway:" in line]
OUTSIDE = (f"import socket,time\ntime.sleep(2)\ns=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)\n"
           f"for i in range(5):\n    s.sendto(b'x',('{gateway[0] if gateway else '192.0.2.1'}',9)); time.sleep(0.3)\n"
           "s.close(); time.sleep(2)\n")


def observe(code, interface_type):
    """Наибольшие счётчики байтов процесса по строкам nettop за время его работы."""
    child = subprocess.Popen([sys.executable, "-I", "-c", code])
    watcher = subprocess.run(["nettop", "-P", "-p", str(child.pid), "-t", interface_type, "-L", "8", "-s", "1", "-x", "-n"],
                             capture_output=True, text=True)
    child.wait()
    rows = [line.split(",") for line in watcher.stdout.split("\n") if f".{child.pid}," in line]
    received = max([int(r[4] or 0) for r in rows], default=0)
    sent = max([int(r[5] or 0) for r in rows], default=0)
    return f"rows {len(rows)}, bytes in {received}, bytes out {sent}"


print("W1. Пять кратковременных соединений только с loopback, наблюдение за loopback:")
print(f"  {observe(LOCAL, 'loopback')}")
print("W2. То же, наблюдение за внешними интерфейсами:")
print(f"  {observe(LOCAL, 'external')}")
print("W3. Контроль: пять датаграмм на шлюз локальной сети, наблюдение за внешними интерфейсами:")
print(f"  {observe(OUTSIDE, 'external')}")
print("W4. То же, наблюдение за loopback:")
print(f"  {observe(OUTSIDE, 'loopback')}")
