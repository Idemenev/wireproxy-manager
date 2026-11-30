#!/usr/bin/env python3
"""Эксперименты к замечанию C-03: как эталонная сборка awg-wireproxy v2.1.0
читает конфигурацию и какие файлы открывает.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Запуск: python3 -I parser.py <wireproxy> <рабочий каталог> <trace.dylib>

Все конфигурации искусственные: ключи случайные, собеседник — 127.0.0.1:9.
Рабочая конфигурация пользователя не читается. В рабочем режиме бинарник
запускается только с адресами локальных сервисов на loopback и на 1,5 — 3
секунды; конфигурации, которые заставили бы его слушать не на loopback,
проверяются только в режиме проверки (-n), без запуска.
"""
import base64
import os
import signal
import subprocess
import sys
import time

REF, WORK, TRACE = sys.argv[1], sys.argv[2], sys.argv[3]
P1, P2, P3 = 25341, 25342, 25343


def key():
    return base64.b64encode(os.urandom(32)).decode()


TUNNEL = f"""[Interface]
Address = 10.200.200.2/32
PrivateKey = {key()}
DNS = 10.200.200.1

[Peer]
PublicKey = {key()}
Endpoint = 127.0.0.1:9
AllowedIPs = 0.0.0.0/0
"""


def write(name, text, raw=False):
    path = os.path.join(WORK, name)
    with open(path, "wb") as f:
        f.write(text if raw else text.encode())
    os.chmod(path, 0o600)
    return path


def check(path, env=None, stdin=None):
    """Режим проверки конфигурации: туннель не поднимается."""
    r = subprocess.run([REF, "-n", "-c", path], capture_output=True, text=True,
                       env={"PATH": "/usr/bin:/bin", "HOME": WORK, **(env or {})}, stdin=stdin, timeout=20)
    out = (r.stdout + r.stderr).strip().split("\n")[-1]
    out = out[20:] if out[:2] == "20" else out      # убрать дату и время
    return "Config OK" if "Config OK" in out else f"error: {out[:78]}"


def listeners(pid):
    def addresses(kind):
        r = subprocess.run(["lsof", "-nP", "-a", "-p", str(pid), *kind, "-Fn"], capture_output=True, text=True)
        return sorted({line[1:] for line in r.stdout.split("\n") if line.startswith("n")})
    return addresses(["-iTCP", "-sTCP:LISTEN"]), addresses(["-iUDP"])


def run(path, env=None, stdin=None, wait=1.5, trace=None):
    """Рабочий режим на короткое время; возвращает слушающие адреса TCP и UDP-сокеты."""
    full_env = {"PATH": "/usr/bin:/bin", "HOME": WORK, **(env or {})}
    if trace:
        full_env.update({"DYLD_INSERT_LIBRARIES": TRACE, "WPM_TRACE": trace})
    p = subprocess.Popen([REF, "-s", "-c", path], stdin=stdin or subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.PIPE, env=full_env)
    time.sleep(wait)
    if p.poll() is not None:
        err = p.stderr.read().decode(errors="replace").strip().split("\n")[-1]
        return f"exited with code {p.returncode}: {err[20:98]}"
    tcp, udp = listeners(p.pid)
    p.send_signal(signal.SIGINT)
    try:
        p.wait(timeout=5)
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()
    return f"TCP listen {tcp or 'none'}; UDP {udp or 'none'}"


def case(title):
    print(f"\n== {title} ==")


print(f"python {sys.version.split()[0]}")
print(f"reference binary: {subprocess.run(['shasum', '-a', '256', REF], capture_output=True, text=True).stdout[:64]}")

case("P1. Что режим проверки (-n) принимает, не запуская: адреса локальных сервисов")
for label, body in [
    ("loopback address", f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n"),
    ("no BindAddress at all", "[Socks5]\n"),
    ("empty BindAddress", "[Socks5]\nBindAddress =\n"),
    ("no host, only port", f"[Socks5]\nBindAddress = :{P1}\n"),
    ("all interfaces", f"[Socks5]\nBindAddress = 0.0.0.0:{P1}\n"),
    ("host name", f"[Socks5]\nBindAddress = localhost:{P1}\n"),
    ("named port", "[Socks5]\nBindAddress = 127.0.0.1:socks\n"),
    ("not an address", "[Socks5]\nBindAddress = not-an-address\n"),
    ("http without BindAddress", "[http]\n"),
    ("TCPClientTunnel without BindAddress", "[TCPClientTunnel]\nTarget = 10.0.0.1:80\n"),
    ("UDPProxyTunnel without BindAddress", "[UDPProxyTunnel]\nTarget = 10.0.0.1:53\n"),
    ("unknown section with an address", f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n[Extra]\nBindAddress = 0.0.0.0:1\n"),
    ("no proxy sections", ""),
]:
    print(f"  {label}: {check(write('p1.conf', TUNNEL + body))}")

case("P2. Какое значение берёт рабочий режим: искусственный туннель, только loopback")
os.environ.pop("WPM_TEST_ADDR", None)
kelvin = "[SocKs5]"
cases = [
    ("baseline", f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n", None),
    ("key repeated, two different ports", f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\nBindAddress = 127.0.0.1:{P2}\n", None),
    ("section repeated", f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n[Socks5]\nBindAddress = 127.0.0.1:{P2}\n", None),
    ("upper-case section, lower-case key", f"[SOCKS5]\nbindaddress = 127.0.0.1:{P1}\n", None),
    ("non-ASCII letter in the section name (KELVIN SIGN)", f"{kelvin}\nBindAddress = 127.0.0.1:{P1}\n", None),
    ("colon as the delimiter", f"[Socks5]\nBindAddress: 127.0.0.1:{P1}\n", None),
    ("line continuation swallows the next line",
     f"[Socks5]\nNote = x \\\nBindAddress = 127.0.0.1:{P1}\nBindAddress = 127.0.0.1:{P2}\n", None),
    ("inline comment with ';'", f"[Socks5]\nBindAddress = 127.0.0.1:{P1} ; 127.0.0.1:{P2}\n", None),
    ("inline comment with '#', no space", f"[Socks5]\nBindAddress = 127.0.0.1:{P1}#127.0.0.1:{P2}\n", None),
    ("double quotes", f"[Socks5]\nBindAddress = \"127.0.0.1:{P1}\"\n", None),
    ("backquotes", f"[Socks5]\nBindAddress = `127.0.0.1:{P1}`\n", None),
    ("value from the environment", "[Socks5]\nBindAddress = $WPM_TEST_ADDR\n", {"WPM_TEST_ADDR": f"127.0.0.1:{P2}"}),
    ("environment variable not set", "[Socks5]\nBindAddress = $WPM_TEST_ADDR\n", None),
    ("spaces around the section name and before the key", f"  [ Socks5 ]\n   BindAddress = 127.0.0.1:{P1}\n", None),
    ("host name localhost", f"[Socks5]\nBindAddress = localhost:{P1}\n", None),
    ("short form 127.1", f"[Socks5]\nBindAddress = 127.1:{P1}\n", None),
    ("leading zero in an octet", f"[Socks5]\nBindAddress = 127.0.0.01:{P1}\n", None),
    ("IPv6 loopback", f"[Socks5]\nBindAddress = [::1]:{P1}\n", None),
    ("IPv4-mapped IPv6", f"[Socks5]\nBindAddress = [::ffff:127.0.0.1]:{P1}\n", None),
    ("port 0", "[Socks5]\nBindAddress = 127.0.0.1:0\n", None),
    ("http, TCPClientTunnel and UDPProxyTunnel",
     f"[http]\nBindAddress = 127.0.0.1:{P1}\n[TCPClientTunnel]\nBindAddress = 127.0.0.1:{P2}\nTarget = 10.0.0.1:80\n"
     f"[UDPProxyTunnel]\nBindAddress = 127.0.0.1:{P3}\nTarget = 10.0.0.1:53\n", None),
]
for label, body, env in cases:
    path = write("p2.conf", TUNNEL + body)
    print(f"  {label}:\n      -n: {check(path, env)}\n      run: {run(path, env)}")
print("  Windows line endings:")
path = write("p2.conf", (TUNNEL + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n").replace("\n", "\r\n"))
print(f"      -n: {check(path)}\n      run: {run(path)}")
print("  byte order mark at the start:")
path = write("p2.conf", b"\xef\xbb\xbf" + (TUNNEL + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n").encode(), raw=True)
print(f"      -n: {check(path)}\n      run: {run(path)}")

case("P3. Связанный файл WGConfig")
write("wg.conf", TUNNEL + f"[Socks5]\nBindAddress = 127.0.0.1:{P2}\n")
main = write("main.conf", f"WGConfig = wg.conf\n\n[Socks5]\nBindAddress = 127.0.0.1:{P1}\n")
print(f"  relative name, main file given by path:\n      -n: {check(main)}\n      run: {run(main)}")
with open(main, "rb") as f:
    print(f"  the same main file given through stdin: -n: {check('/dev/stdin', stdin=f)}")
main = write("main.conf", f"[DEFAULT]\nWGConfig = wg.conf\n\n[Socks5]\nBindAddress = 127.0.0.1:{P1}\n")
print(f"  WGConfig inside a section named [DEFAULT]: -n: {check(main)}")
main = write("main.conf", f"WGConfig = $WPM_TEST_PATH\n\n[Socks5]\nBindAddress = 127.0.0.1:{P1}\n")
print(f"  WGConfig given as an environment reference: -n: "
      f"{check(main, {'WPM_TEST_PATH': os.path.join(WORK, 'wg.conf')})}")
main = write("main.conf", TUNNEL + f"WGConfig = wg.conf\n[Socks5]\nBindAddress = 127.0.0.1:{P1}\n")
print(f"  WGConfig written after a section, not at the top: -n: {check(main)}; run: {run(main)}")

case("P4. Какие файлы открывает бинарник, получив конфигурацию через stdin")
snapshot = write("snapshot.conf", TUNNEL + f"[Socks5]\nBindAddress = 127.0.0.1:{P1}\n[http]\nBindAddress = 127.0.0.1:{P2}\n")
decoy = write("wireproxy.conf", "this file must not be read\n")      # $HOME/.config не создаётся
for mode in ("check", "run"):
    log = os.path.join(WORK, f"trace-{mode}.txt")
    with open(snapshot, "rb") as f:
        if mode == "check":
            env = {"PATH": "/usr/bin:/bin", "HOME": WORK, "DYLD_INSERT_LIBRARIES": TRACE, "WPM_TRACE": log}
            r = subprocess.run([REF, "-n", "-c", "/dev/stdin"], stdin=f, capture_output=True, text=True, env=env)
            result = (r.stdout + r.stderr).strip()[-40:]
        else:
            result = run("/dev/stdin", stdin=f, wait=3, trace=log)
    opened = [line.strip() for line in open(log)] if os.path.exists(log) else []
    in_work = [o for o in opened if WORK in o]
    print(f"  {mode}: {result}")
    print(f"      files opened: {len(opened)}; inside the working directory: {in_work or 'none'}")
    for o in sorted(set(opened)):
        print(f"        {o}")
