#!/usr/bin/env python3
"""Эксперименты к вопросу PR-010: границы записей в датаграммном сокете и
безопасность обработки при потерях, о которых транспорт не сообщает.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Секрет — искусственный. Запуск: python3 -I records.py <recchild> [wireproxy]
"""
import itertools
import os
import random
import re
import socket
import subprocess
import sys
import time

CHILD = sys.argv[1]
REF = sys.argv[2] if len(sys.argv) > 2 else ""

# Искусственный секрет: 44 символа, как у ключа в base64. Настоящим ключом не является.
SECRET = "FAKE0key1for2tests3only4ABCDEFGHIJKLMNOPQRS="
FRAGMENT = 6  # фрагмент секрета такой длины в опубликованном тексте считается утечкой

SNDBUF = 131072
RCVBUF = 4 * 1024 * 1024

HEADER = re.compile(rb"^(?:(?:DEBUG|ERROR): )?\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2} ")
FIELD = re.compile(rb"(?i)\b(credentials|password|private_?key|preshared_?key)(\s*[=:]\s*|\s+)\S+")
OMITTED = b"Log entry omitted for security reasons."


def capture(args, recv_size=SNDBUF, rcvbuf=RCVBUF, sndbuf=SNDBUF, read="live", stdin=None):
    """Запускает программу со stdout и stderr в датаграммном сокете.

    Возвращает список (данные, усечена ли датаграмма) и код завершения.
    read: live — читать, пока программа работает; after — только после её
    завершения; slow — читать с задержками, чтобы очередь переполнялась.
    """
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
    if sndbuf:
        theirs.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, sndbuf)
    if rcvbuf:
        ours.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, rcvbuf)
    proc = subprocess.Popen(args, stdin=stdin or subprocess.DEVNULL,
                            stdout=theirs.fileno(), stderr=theirs.fileno())
    theirs.close()
    ours.setblocking(False)
    got = []

    def drain(limit=None):
        count = 0
        resets = 0
        while limit is None or count < limit:
            try:
                data, _, flags, _ = ours.recvmsg(recv_size)
            except BlockingIOError:
                return count
            except ConnectionResetError:
                resets += 1
                if resets > 3:
                    return count
                continue
            got.append((data, bool(flags & socket.MSG_TRUNC)))
            count += 1
        return count

    while proc.poll() is None:
        if read == "live":
            drain()
            time.sleep(0.0002)
        elif read == "slow":
            drain(limit=3)
            time.sleep(0.001)
        else:
            time.sleep(0.005)
    drain()
    ours.close()
    return got, proc.returncode


def redact(line):
    line = line.replace(SECRET.encode(), b"[REDACTED]")
    return FIELD.sub(lambda m: m.group(1) + m.group(2) + b"[REDACTED]", line)


def policy_join(datagrams):
    """Собрать поток и резать по переводу строки: перевод строки считается
    признаком полной записи."""
    stream = b"".join(d for d, _ in datagrams)
    lines = stream.split(b"\n")
    return [redact(line) for line in lines[:-1]]


def policy_newline(datagrams):
    """Без склейки датаграмм; датаграмма публикуется, если кончается переводом
    строки."""
    out = []
    for data, truncated in datagrams:
        if not truncated and data.endswith(b"\n"):
            out += [redact(line) for line in data[:-1].split(b"\n")]
        elif not out or out[-1] != OMITTED:
            out.append(OMITTED)
    return out


def policy_atomic(datagrams):
    """Без склейки датаграмм; датаграмма публикуется, только если она не
    усечена, начинается с заголовка пакета log и кончается переводом строки."""
    out = []
    for data, truncated in datagrams:
        if not truncated and HEADER.match(data) and data.endswith(b"\n"):
            out += [redact(line) for line in data[:-1].split(b"\n")]
        elif not out or out[-1] != OMITTED:
            out.append(OMITTED)
    return out


POLICIES = [("join by newline", policy_join),
            ("newline-terminated datagram", policy_newline),
            ("atomic datagram with log header", policy_atomic)]

FRAGMENTS = {SECRET[i:i + FRAGMENT].encode() for i in range(len(SECRET) - FRAGMENT + 1)}


def leaks(published):
    text = b"\n".join(published)
    return any(f in text for f in FRAGMENTS)


def loss_patterns(count, rng):
    """Какие датаграммы потеряны. До 12 датаграмм — все варианты, иначе
    случайные с тремя долями потерь."""
    if count <= 12:
        for mask in itertools.product((False, True), repeat=count):
            yield mask
        return
    yield tuple(False for _ in range(count))
    for share in (0.02, 0.1, 0.3, 0.5):
        for _ in range(3000):
            yield tuple(rng.random() < share for _ in range(count))


def compare(title, datagrams):
    rng = random.Random(20261130)
    patterns = list(loss_patterns(len(datagrams), rng))
    print(f"{title}: {len(datagrams)} datagrams, {len(patterns)} loss patterns")
    for name, policy in POLICIES:
        leaking = 0
        for mask in patterns:
            kept = [d for d, lost in zip(datagrams, mask) if not lost]
            if leaks(policy(kept)):
                leaking += 1
        no_loss = policy(datagrams)
        real = sum(1 for line in no_loss if line != OMITTED)
        print(f"  {name}: leaking patterns {leaking} of {len(patterns)}; "
              f"without loss publishes {real} lines, omitted markers "
              f"{sum(1 for line in no_loss if line == OMITTED)}, "
              f"leak without loss: {'yes' if leaks(no_loss) else 'no'}")


def show(datagrams, limit=8):
    for data, truncated in datagrams[:limit]:
        text = data[:70].decode("utf-8", "replace").replace("\n", "\\n")
        mark = " TRUNCATED" if truncated else ""
        tail = "…" if len(data) > 70 else ""
        print(f"  [{len(data)} B{mark}] {text}{tail}")
    if len(datagrams) > limit:
        print(f"  … and {len(datagrams) - limit} more")


def case(title):
    print(f"\n== {title} ==")


print(f"python {sys.version.split()[0]}")

case("D1. Усечение: запись 5000 байт, приёмный буфер программы 4096 байт, затем 131072 байта")
for recv_size in (4096, SNDBUF):
    got, code = capture([CHILD, "-mode", "sizes", "-sizes", "4960,10"], recv_size=recv_size)
    print(f"receive buffer {recv_size}: exit code {code}")
    show(got)

case("D2. Пакет log, 50 горутин по 2000 записей одновременно, получатель читает")
got, code = capture([CHILD, "-mode", "log", "-workers", "50", "-n", "2000", "-size", "150"])
whole = re.compile(rb"^DEBUG: \d{4}/\d\d/\d\d \d\d:\d\d:\d\d worker \d{3} record \d{6} x{150} end-of-record\n$")
bad = [d for d, t in got if t or not whole.match(d)]
print(f"exit code {code}; sent 100000 records; received {len(got)} datagrams; "
      f"datagrams that are not exactly one whole record: {len(bad)}")

case("D3. Пакет log, получатель читает медленно: настоящие потери при переполнении очереди")
got, code = capture([CHILD, "-mode", "log", "-workers", "50", "-n", "2000", "-size", "150"],
                    rcvbuf=0, read="slow")
bad = [d for d, t in got if t or not whole.match(d)]
print(f"exit code {code}; sent 100000 records; received {len(got)} datagrams; "
      f"datagrams that are not exactly one whole record: {len(bad)}")

case("D4. Пакет log, длина датаграммы у предела 131072 байта")
# Заголовок "ГГГГ/ММ/ДД ЧЧ:ММ:СС " — 20 байт, "record N " — 9, " end-of-record\n" — 15.
got, code = capture([CHILD, "-mode", "sizes", "-sizes", "56,65492,131028,131029,200000,56"])
print(f"exit code {code}; written 6 records; received {len(got)} datagrams, sizes "
      f"{[len(d) for d, _ in got]}; every datagram starts with the header and ends with newline: "
      f"{all(HEADER.match(d) and d.endswith(bytes([10])) for d, _ in got)}")

case("D5. Пакет log, одна запись из трёх строк")
got, code = capture([CHILD, "-mode", "multiline", "-secret", SECRET])
show(got)
print("  published by the atomic policy:")
for line in policy_atomic(got):
    print("    " + line.decode())

case("D6. Запись без заголовка одним вызовом Write (fmt.Fprintln)")
got, code = capture([CHILD, "-mode", "println"])
show(got)

case("D7. Встроенная функция println среды выполнения Go")
got_builtin, code = capture([CHILD, "-mode", "builtin", "-secret", SECRET])
show(got_builtin)

case("D8. Аварийное завершение (panic) с секретом в сообщении")
got_panic, code = capture([CHILD, "-mode", "panic", "-secret", SECRET])
print(f"exit code {code}; {len(got_panic)} datagrams, "
      f"{sum(1 for d, _ in got_panic if d.endswith(bytes([10])))} end with newline, "
      f"{sum(1 for d, _ in got_panic if HEADER.match(d))} start with the log header")
show(got_panic, limit=6)

case("D9. Строка тремя вызовами Write, секрет разрезан посередине")
got_pieces, code = capture([CHILD, "-mode", "pieces", "-secret", SECRET])
show(got_pieces)

case("D10. Поток строк через буфер 256 байт: границы записи не совпадают со строками")
got_bufio, code = capture([CHILD, "-mode", "bufio", "-n", "40", "-chunk", "256", "-secret", SECRET])
show(got_bufio, limit=4)

case("D11. Сравнение правил обработки при потере целых датаграмм, о которой получатель не знает")
compare("three writes (D9)", [d for d in got_pieces])
compare("buffered stream (D10)", [d for d in got_bufio])
compare("runtime println (D7)", [d for d in got_builtin])
compare("panic (D8)", [d for d in got_panic])
got_mixed, _ = capture([CHILD, "-mode", "bufio", "-n", "400", "-chunk", "150", "-secret", SECRET])
compare("buffered stream, 150-byte buffer, 400 lines", got_mixed)

case("D12. Настоящие потери: поток кусками по 256 байт, очередь по умолчанию, получатель читает медленно")
# 300000 строк пишутся десятки миллисекунд: получатель успевает вычитывать очередь
# несколько раз, поэтому потери приходятся и на середину потока.
total = {name: [0, 0] for name, _ in POLICIES}
received = 0
runs = 10
for _ in range(runs):
    got, code = capture([CHILD, "-mode", "chunks", "-n", "300000", "-chunk", "256", "-secret", SECRET],
                        rcvbuf=0, sndbuf=0, read="slow")
    received += len(got)
    for name, policy in POLICIES:
        published = policy(got)
        total[name][0] += 1 if leaks(published) else 0
        total[name][1] += sum(1 for line in published if line != OMITTED)
sent = runs * (300000 * len(f"DEBUG: 2026/11/30 10:00:00 peer 1000 credentials {SECRET} accepted\n") // 256)
print(f"{runs} runs; about {sent} datagrams written, {received} received")
for name, _ in POLICIES:
    print(f"  {name}: runs with a leak {total[name][0]} of {runs}; lines published {total[name][1]}")

if REF and os.access(REF, os.X_OK):
    case("D13. Эталонный бинарник: структура датаграмм на двух безопасных путях")
    got, code = capture([REF, "-c", "/nonexistent-dir/none.conf"])
    print(f"missing configuration: exit code {code}")
    show(got)
    print(f"  accepted by the atomic policy: "
          f"{[bool(not t and HEADER.match(d) and d.endswith(bytes([10]))) for d, t in got]}")
    example = os.path.join(os.path.dirname(os.path.dirname(REF)), "examples", "awg.conf.example")
    if os.path.isfile(example):
        with open(example, "rb") as source:
            got, code = capture([REF, "-n", "-c", "/dev/stdin"], stdin=source)
        print(f"configuration check of the public example: exit code {code}")
        show(got)
        print(f"  accepted by the atomic policy: "
              f"{[bool(not t and HEADER.match(d) and d.endswith(bytes([10]))) for d, t in got]}")
else:
    print(f"\nЭталонный бинарник не найден: {REF or '(не задан)'} — случай D13 пропущен")
