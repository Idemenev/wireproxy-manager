#!/usr/bin/env python3
"""Эксперименты к замечанию C-03 (вторая часть): подстановки go-ini, повторная
трактовка значений эталонной сборкой awg-wireproxy v2.1.0 и окружение процесса.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Запуск: python3 -I interp.py <wireproxy> <рабочий каталог> <trace.dylib>

Все конфигурации искусственные: ключи случайные, собеседник — 127.0.0.1:9.
Рабочая конфигурация пользователя не читается. В рабочем режиме бинарник
запускается только с адресами на loopback и на 1,5 секунды.
"""
import base64
import os
import signal
import socket
import subprocess
import sys
import time

REF, WORK, TRACE = sys.argv[1], sys.argv[2], sys.argv[3]
P1, P2, P3 = 25351, 25352, 25353
BASE_ENV = {"PATH": "/usr/bin:/bin", "HOME": WORK}


def key():
    return base64.b64encode(os.urandom(32)).decode()


def tunnel(private="", public="", interface="", endpoint="127.0.0.1:9"):
    return (f"[Interface]\nAddress = 10.200.200.2/32\nPrivateKey = {private or key()}\n"
            f"DNS = 10.200.200.1\n{interface}\n"
            f"[Peer]\nPublicKey = {public or key()}\nEndpoint = {endpoint}\nAllowedIPs = 0.0.0.0/0\n")


def write(text):
    path = os.path.join(WORK, "case.conf")
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, 0o600)
    return path


def last_line(text):
    line = text.strip().split("\n")[-1]
    return line[20:] if line[:2] == "20" else line      # убрать дату и время


def check(text, env=None, base=BASE_ENV):
    """Режим проверки конфигурации: туннель не поднимается."""
    r = subprocess.run([REF, "-n", "-c", "/dev/stdin"], input=text, capture_output=True, text=True,
                       env={**base, **(env or {})}, timeout=20)
    out = last_line(r.stdout + r.stderr)
    return "Config OK" if "Config OK" in out else f"error: {out[:90]}"


def listening(pid):
    r = subprocess.run(["lsof", "-nP", "-a", "-p", str(pid), "-iTCP", "-sTCP:LISTEN", "-Fn"],
                       capture_output=True, text=True)
    return sorted({line[1:] for line in r.stdout.split("\n") if line.startswith("n")})


def run(text, env=None, base=BASE_ENV, probe=None, path=None):
    """Рабочий режим на 1,5 секунды; возвращает слушающие адреса TCP."""
    stdin = subprocess.PIPE if path is None else subprocess.DEVNULL
    p = subprocess.Popen([REF, "-s", "-c", path or "/dev/stdin"], stdin=stdin, stdout=subprocess.DEVNULL,
                         stderr=subprocess.PIPE, env={**base, **(env or {})})
    if path is None:
        p.stdin.write(text.encode())
        p.stdin.close()
    time.sleep(1.5)
    if p.poll() is not None:
        output = p.stderr.read().decode(errors="replace")
        panic = [line for line in output.split("\n") if line.startswith("panic:")]
        return f"exited with code {p.returncode}: {(panic[0] if panic else last_line(output))[:80]}"
    result = f"TCP listen {listening(p.pid) or 'none'}"
    if probe:
        result += f"; {probe()}"
    p.send_signal(signal.SIGINT)
    try:
        p.wait(timeout=5)
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()
    return result


def socks_auth(port, user, password):
    """Согласование SOCKS5 с именем и паролем; соединений наружу не делает."""
    with socket.create_connection(("127.0.0.1", port), timeout=3) as s:
        s.sendall(b"\x05\x01\x02")
        if s.recv(2) != b"\x05\x02":
            return "no password method"
        s.sendall(bytes([1, len(user)]) + user + bytes([len(password)]) + password)
        return "accepted" if s.recv(2) == b"\x01\x00" else "rejected"


def case(title):
    print(f"\n== {title} ==")


print(f"python {sys.version.split()[0]}")
print(f"reference binary: {subprocess.run(['shasum', '-a', '256', REF], capture_output=True, text=True).stdout[:64]}")

case("I1. Подстановка %(ключ)s в адресе прослушивания: рабочий режим, только loopback")
for label, text, env in [
    ("baseline, no substitution", tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n", None),
    ("whole value from a key of the same section",
     tunnel() + f"[Socks5]\nBindAddress = %(Note)s\nNote = 127.0.0.1:{P2}\n", None),
    ("part of the value from a key of the same section",
     tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:%(Port)s\nPort = {P2}\n", None),
    ("value from a key before the first section",
     f"Addr = 127.0.0.1:{P2}\n" + tunnel() + "[Socks5]\nBindAddress = %(Addr)s\n", None),
    ("chain of two substitutions",
     tunnel() + f"[Socks5]\nBindAddress = %(a)s\na = %(b)s\nb = 127.0.0.1:{P2}\n", None),
    ("substitution, then the environment",
     tunnel() + "[Socks5]\nBindAddress = %(a)s\na = $WPM_TEST_ADDR\n", {"WPM_TEST_ADDR": f"127.0.0.1:{P3}"}),
    ("key that does not exist",
     tunnel() + "[Socks5]\nBindAddress = %(nokey)s\n", None),
]:
    print(f"  {label}:\n      -n: {check(text, env)}\n      run: {run(text, env)}")

case("I2. Подстановка в других ключах: режим проверки")
for label, text, env in [
    ("PrivateKey through a key holding $NAME, variable not set",
     tunnel(private="%(k)s", interface="k = $WPM_UNSET_VARIABLE\n") + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n", None),
    ("PrivateKey through a key holding $NAME, variable set",
     tunnel(private="%(k)s", interface="k = $WPM_TEST_KEY\n") + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n",
     {"WPM_TEST_KEY": key()}),
    ("PublicKey refers to a key that does not exist",
     tunnel(public="%(nokey)s") + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n", None),
    ("TunnelDomains refers to a key holding an invalid pattern",
     tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\nTunnelDomains = %(x)s\nx = (\n", None),
    ("TunnelDomains holds an invalid pattern itself",
     tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\nTunnelDomains = (\n", None),
]:
    print(f"  {label}: {check(text, env)}")

case("I3. Действует ли секция [DEFAULT] как ключи до первой секции: режим проверки")
for label, text in [
    ("WGConfig before the first section, file does not exist",
     f"WGConfig = {WORK}/absent.conf\n" + tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n"),
    ("WGConfig inside [DEFAULT] at the very beginning of the file",
     f"[DEFAULT]\nWGConfig = {WORK}/absent.conf\n" + tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n"),
    ("WGConfig inside [DEFAULT] after the other sections",
     tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n[DEFAULT]\nWGConfig = {WORK}/absent.conf\n"),
    ("WGConfig inside [default]",
     tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n[default]\nWGConfig = {WORK}/absent.conf\n"),
    ("WGConfig inside [Other]",
     tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n[Other]\nWGConfig = {WORK}/absent.conf\n"),
]:
    print(f"  {label}: {check(text).replace(WORK, '<work>')[:60]}")

case("I4. Числа, логические значения и имя узла: режим проверки")
for label, text in [
    ("MTU = 1420", tunnel(interface="MTU = 1420\n")),
    ("MTU = 0x58c", tunnel(interface="MTU = 0x58c\n")),
    ("MTU = 0o2614", tunnel(interface="MTU = 0o2614\n")),
    ("MTU = 02614", tunnel(interface="MTU = 02614\n")),
    ("MTU = 1_420", tunnel(interface="MTU = 1_420\n")),
    ("MTU = +1420", tunnel(interface="MTU = +1420\n")),
    ("MTU = 14x", tunnel(interface="MTU = 14x\n")),
    ("TCPServerTunnel ListenPort = 0x50", tunnel() + "[TCPServerTunnel]\nListenPort = 0x50\nTarget = 127.0.0.1:80\n"),
    ("LogDomains = yes", tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\nLogDomains = yes\n"),
    ("LogDomains = On", tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\nLogDomains = On\n"),
    ("LogDomains = maybe", tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\nLogDomains = maybe\n"),
    ("Endpoint = LOCALHOST:9", tunnel(endpoint="LOCALHOST:9")),
]:
    print(f"  {label}: {check(text)}")

case("V1. Пустое окружение")
plain = tunnel() + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n"
print(f"  -n: {check(plain, base={})}")
print(f"  run: {run(plain, base={})}")

case("V2. В окружении только служебные имена; секреты под служебными именами")
secret_key, user, password = key(), b"probe-user", os.urandom(9).hex().encode()
names = {"WIREPROXY_MANAGER_TOKEN": os.urandom(16).hex(), "WIREPROXY_MANAGER_ENV_1": secret_key,
         "WIREPROXY_MANAGER_ENV_2": user.decode(), "WIREPROXY_MANAGER_ENV_3": password.decode()}
renamed = (tunnel(private="$WIREPROXY_MANAGER_ENV_1") + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n"
           "Username = $WIREPROXY_MANAGER_ENV_2\nPassword = $WIREPROXY_MANAGER_ENV_3\n")
print(f"  -n: {check(renamed, names, base={})}")
print(f"  -n, variables absent: {check(renamed, base={})}")
print("  run: " + run(renamed, names, base={}, probe=lambda: (
    f"right password {socks_auth(P1, user, password)}, wrong password {socks_auth(P1, user, b'wrong')}")))

case("V3. Переменные загрузчика и среды выполнения меняют поведение бинарника")
trace_file = os.path.join(WORK, "trace.txt")
check(plain, {"DYLD_INSERT_LIBRARIES": TRACE, "WPM_TRACE": trace_file})
lines = open(trace_file).read().count("\n") if os.path.exists(trace_file) else 0
print(f"  DYLD_INSERT_LIBRARIES: injected library recorded {lines} open call(s)")
for label, env in [("no variable", {}), ("GODEBUG=inittrace=1", {"GODEBUG": "inittrace=1"})]:
    r = subprocess.run([REF, "-n", "-c", "/dev/stdin"], input=plain, capture_output=True, text=True,
                       env={**BASE_ENV, **env}, timeout=20)
    print(f"  {label}: {len((r.stdout + r.stderr).strip().splitlines())} line(s) of output")

case("V4. WIREPROXY_ADMIN включает веб-панель: рабочий режим, только loopback")
config_path = write(plain)
print(f"  no variable: {run(None, path=config_path)}")
print(f"  WIREPROXY_ADMIN=127.0.0.1:{P3}: {run(None, {'WIREPROXY_ADMIN': f'127.0.0.1:{P3}'}, path=config_path)}")
