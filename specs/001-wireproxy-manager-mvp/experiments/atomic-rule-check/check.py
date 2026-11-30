#!/usr/bin/env python3
"""Проверка правила обработки датаграмм из решения R-24 и его усиления.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Все секреты — искусственные. Запуск: python3 -I check.py [panicchild]

Писатель здесь — произвольная программа: она может писать запись любыми
частями. Потеря — исчезновение целой датаграммы, о котором получатель не
знает. Нарушением считается публикация датаграммы, в которую попала только
часть вхождения известного секрета: такую часть фильтр распознать не может.
"""
import random
import re
import socket
import subprocess
import sys

HEADER = re.compile(rb"^(?:(?:DEBUG|ERROR): )?\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2} ")
OMITTED = b"Log entry omitted for security reasons."


def ends_line(d):
    return d.endswith(b"\n")


def tail_of_secret(d, secrets):
    """Начинается ли датаграмма с окончания известного секрета (не с целого)."""
    return any(d.startswith(s[-k:]) for s in secrets for k in range(1, len(s)))


def rule_r24(d, secrets):
    return bool(HEADER.match(d)) and ends_line(d)


def rule_r24_tail(d, secrets):
    return rule_r24(d, secrets) and not tail_of_secret(d, secrets)


def rule_line_tail(d, secrets):
    return ends_line(d) and not tail_of_secret(d, secrets)


RULES = [("R-24: header and newline", rule_r24),
         ("R-24 plus secret-tail check", rule_r24_tail),
         ("newline plus secret-tail check, no header", rule_line_tail)]


def redact_union(text, secrets):
    """Заменяет объединение всех вхождений всех секретов."""
    covered = [False] * len(text)
    for s in secrets:
        start = text.find(s)
        while start >= 0:
            for i in range(start, start + len(s)):
                covered[i] = True
            start = text.find(s, start + 1)
    out, i = b"", 0
    while i < len(text):
        if covered[i]:
            while i < len(text) and covered[i]:
                i += 1
            out += b"[REDACTED]"
        else:
            out += text[i:i + 1]
            i += 1
    return out


def redact_sequential(text, secrets):
    for s in secrets:
        text = text.replace(s, b"[REDACTED]")
    return text


def through_socket(pieces):
    """Пропускает куски через настоящую пару датаграммных сокетов."""
    a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
    b.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 131072)
    got = []
    for piece in pieces:
        b.send(piece)
        got.append(a.recv(131072))
    a.close()
    b.close()
    return got


def show_case(title, pieces, lost, secrets):
    print(f"\n== {title} ==")
    received = through_socket([p for i, p in enumerate(pieces) if i not in lost])
    for i, p in enumerate(pieces):
        mark = "lost    " if i in lost else "received"
        print(f"  write {i + 1} [{mark}] {p.decode().replace(chr(10), chr(92) + 'n')}")
    for name, rule in RULES[:2]:
        published = [redact_union(d, secrets).decode().rstrip("\n") if rule(d, secrets)
                     else OMITTED.decode() for d in received]
        print(f"  {name}: {published}")


def case(title):
    print(f"\n== {title} ==")


print(f"python {sys.version.split()[0]}")

show_case("K1. Секрет кончается началом заголовка; первая часть записи потеряна",
          [b"DEBUG: 2026/11/30 10:00:00 proxy password=Winter",
           b"2026/11/30 10:00:01 route: example -> upstream\n"],
          {0}, [b"Winter2026"])

show_case("K2. Секрет содержит текст, похожий на заголовок; первая часть потеряна",
          [b"ERROR: 2026/11/30 10:00:00 auth token tok",
           b"2026/11/30 10:00:00 9f8e7d6c5b4a rejected\n"],
          {0}, [b"tok2026/11/30 10:00:00 9f8e7d6c5b4a"])

show_case("K3. То же без потерь: обе части получены",
          [b"ERROR: 2026/11/30 10:00:00 auth token tok",
           b"2026/11/30 10:00:00 9f8e7d6c5b4a rejected\n"],
          set(), [b"tok2026/11/30 10:00:00 9f8e7d6c5b4a"])

show_case("K4. Значение секретного поля неизвестно; часть с именем поля потеряна",
          [b"DEBUG: 2026/11/30 10:00:00 device private_key=",
           b"2026/11/30 10:00:00 0a1b2c3d4e5f60718293a4b5c6d7e8f9\n"],
          {0}, [b"another-known-value="])
print("  the same bytes written by a program as one complete record:")
honest = through_socket([b"2026/11/30 10:00:00 0a1b2c3d4e5f60718293a4b5c6d7e8f9\n"])
print(f"  received {honest[0]!r} — the receiver cannot tell the two cases apart")

case("K5. Пересекающиеся вхождения двух секретов в одной записи")
line = b"2026/11/30 10:00:00 value alphaBRAVOcharlie end\n"
pair = [b"alphaBRAVO", b"BRAVOcharlie"]
print(f"  replace one by one:      {redact_sequential(line, pair).decode().rstrip()}")
print(f"  replace union of ranges: {redact_union(line, pair).decode().rstrip()}")

if len(sys.argv) > 1:
    case("K6. Аварийное сообщение Go из нескольких строк: заголовок не от пакета log")
    a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
    b.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 131072)
    secret = b"FAKE0key1for2tests3only4ABCDEFGHIJKLMNOPQRS="
    proc = subprocess.Popen([sys.argv[1], secret.decode()], stdin=subprocess.DEVNULL,
                            stdout=b.fileno(), stderr=b.fileno())
    b.close()
    proc.wait()
    a.setblocking(False)
    got = []
    while True:
        try:
            got.append(a.recv(131072))
        except (BlockingIOError, ConnectionResetError):
            break
    a.close()
    print(f"  exit code {proc.returncode}; {len(got)} datagrams; first ones:")
    for d in got[:7]:
        accepted = rule_r24(d, [secret])
        text = d.decode("utf-8", "replace").replace("\n", "\\n").replace("\t", "\\t")
        print(f"    [{len(d):3} B] accepted by R-24: {'yes' if accepted else 'no '}  {text[:74]}")
    for d in got:
        if rule_r24(d, [secret]):
            print(f"  published: {redact_union(d, [secret]).decode().rstrip()}")

case("M1. Случайный писатель: случайные секреты, деление на записи и потери")
# Алфавит нарочно узкий и состоит из знаков заголовка, чтобы совпадения
# окончаний секретов с началом записей были частыми.
rng = random.Random(20261130)
ALPHABET = b"DE2061/: xy="
HEADERS = [b"2026/11/30 10:00:00 ", b"DEBUG: 2026/11/30 10:00:00 ", b"ERROR: 2026/11/30 10:00:00 "]
TRIALS = 200000
violations = {name: 0 for name, _ in RULES}
accepted = {name: 0 for name, _ in RULES}
first_example = {}
datagrams_seen = 0
for trial in range(TRIALS):
    secrets = []
    for _ in range(rng.randint(1, 3)):
        secrets.append(bytes(rng.choice(ALPHABET) for _ in range(rng.randint(1, 9))))
    stream = b""
    for _ in range(rng.randint(2, 8)):
        kind = rng.random()
        if kind < 0.30:
            stream += rng.choice(HEADERS)
        elif kind < 0.60:
            stream += rng.choice(secrets)
        elif kind < 0.80:
            stream += b"\n"
        else:
            stream += bytes(rng.choice(ALPHABET) for _ in range(rng.randint(1, 6)))
    stream += b"\n"
    cuts = sorted(set(rng.randrange(1, len(stream)) for _ in range(rng.randint(0, 5)))) if len(stream) > 1 else []
    bounds = list(zip([0] + cuts, cuts + [len(stream)]))
    # Все вхождения всех секретов в поток, в том числе случайные.
    occurrences = []
    for s in secrets:
        start = stream.find(s)
        while start >= 0:
            occurrences.append((start, start + len(s)))
            start = stream.find(s, start + 1)
    for a_, b_ in bounds:
        if rng.random() < 0.3:
            continue  # датаграмма потеряна; на решение об остальных это не влияет
        datagram = stream[a_:b_]
        datagrams_seen += 1
        partial = any(s < b_ and e > a_ and not (s >= a_ and e <= b_) for s, e in occurrences)
        for name, rule in RULES:
            if rule(datagram, secrets):
                accepted[name] += 1
                if partial:
                    violations[name] += 1
                    first_example.setdefault(name, (secrets, [stream[x:y] for x, y in bounds], datagram))
print(f"  {TRIALS} writers, {datagrams_seen} received datagrams")
for name, _ in RULES:
    print(f"  {name}: accepted {accepted[name]}, accepted with a partial secret {violations[name]}")
if RULES[0][0] in first_example:
    secrets, writes, datagram = first_example[RULES[0][0]]
    print(f"  first counterexample found for R-24: secrets {secrets}, writes {writes}, published {datagram!r}")

case("M2. Сколько целых записей пакета log отклоняет проверка окончаний")
rng = random.Random(7)
record = {"std": b"2026/11/30 10:00:00 message\n", "DEBUG": b"DEBUG: 2026/11/30 10:00:00 message\n",
          "ERROR": b"ERROR: 2026/11/30 10:00:00 message\n"}
kinds = {
    "base64 key, 44 characters ending with '='": lambda: bytes(rng.choice(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/") for _ in range(43)) + b"=",
    "hex form of a key, 64 characters": lambda: bytes(rng.choice(b"0123456789abcdef") for _ in range(64)),
    "password, 12 letters and digits": lambda: bytes(rng.choice(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789") for _ in range(12)),
}
for label, make in kinds.items():
    hit = {k: 0 for k in record}
    n = 100000
    for _ in range(n):
        s = [make()]
        for k, d in record.items():
            if tail_of_secret(d, s):
                hit[k] += 1
    print(f"  {label}: " + ", ".join(f"{k} records rejected for {hit[k] * 100 / n:.1f}% of secrets" for k in record))
