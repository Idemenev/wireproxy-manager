#!/usr/bin/env python3
"""Эксперименты: stdout и stderr программы на Go направлены прямо в обычный файл.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Запуск: python3 -I filesink.py <logchild> <рабочий каталог> [wireproxy]
logchild — программа из ../dgram-stdio/child. Эталонный бинарник запускается
только с несуществующим путём конфигурации: туннель не поднимается.
"""
import fcntl
import json
import os
import resource
import select
import signal
import struct
import subprocess
import sys
import time

CHILD, WORK = sys.argv[1], sys.argv[2]
REF = sys.argv[3] if len(sys.argv) > 3 else ""
REPORT = os.path.join(WORK, "report.json")
F_PUNCHHOLE = 99  # <sys/fcntl.h>


def case(title):
    print(f"\n== {title} ==")


def open_log(name, append=True):
    path = os.path.join(WORK, name)
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | (os.O_APPEND if append else 0)
    return path, os.open(path, flags, 0o600)


def spawn(fd, *args, preexec=None):
    if os.path.exists(REPORT):
        os.remove(REPORT)
    return subprocess.Popen([CHILD, *args], stdin=subprocess.DEVNULL, stdout=fd, stderr=fd,
                            env={"REPORT": REPORT}, preexec_fn=preexec)


def report():
    with open(REPORT) as f:
        r = json.load(f)
    return (f"attempted {r['attempted']}, ok {r['ok']}, errors {r['errors'] or 'none'}, "
            f"longest write {r['maxWriteMs']:.2f} ms, finished: {r['finished'] or 'not finished'}")


def lines_of(path):
    with open(path, "rb") as f:
        return f.read().split(b"\n")[:-1]


print(f"python {sys.version.split()[0]}; work directory on "
      f"{subprocess.run(['df', '-T', 'apfs', WORK], capture_output=True, text=True).stdout.splitlines()[-1].split()[0]}")

case("F1. Запись в файл с O_APPEND: 200000 записей по 100 байт подряд")
path, fd = open_log("f1.log")
p = spawn(fd, "-mode", "burst", "-n", "200000", "-size", "100")
p.wait()
got = lines_of(path)
in_order = all(line.startswith(b"line %06d" % (i + 1)) for i, line in enumerate(got))
print(f"exit code {p.returncode}; {report()}")
print(f"file: {os.path.getsize(path)} bytes, {len(got)} lines, all whole and in order: {in_order}")
os.close(fd)

case("F2. Чтение по событию записи (kqueue), пока программа пишет")
path, fd = open_log("f2.log")
reader = os.open(path, os.O_RDONLY)
kq = select.kqueue()
kq.control([select.kevent(reader, select.KQ_FILTER_VNODE, select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                          select.KQ_NOTE_WRITE | select.KQ_NOTE_EXTEND)], 0)
before = resource.getrusage(resource.RUSAGE_SELF)
p = spawn(fd, "-mode", "steady", "-n", "3000", "-interval", "1ms")
received, wakeups = b"", 0
while True:
    events = kq.control(None, 8, 0.2)
    if events:
        wakeups += 1
    while True:
        chunk = os.read(reader, 65536)
        if not chunk:
            break
        received += chunk
    if p.poll() is not None and not events:
        break
after = resource.getrusage(resource.RUSAGE_SELF)
cpu = (after.ru_utime + after.ru_stime) - (before.ru_utime + before.ru_stime)
print(f"exit code {p.returncode}; {report()}")
print(f"reader: {received.count(bytes([10]))} lines, {wakeups} wakeups, {cpu * 1000:.0f} ms of CPU for the whole run")
os.close(reader)
os.close(fd)

case("F3. Файл переименован, пока программа пишет")
path, fd = open_log("f3.log")
p = spawn(fd, "-mode", "steady", "-n", "400", "-interval", "2ms")
time.sleep(0.3)
os.rename(path, path + ".1")
p.wait()
print(f"exit code {p.returncode}; {report()}")
print(f"renamed file: {len(lines_of(path + '.1'))} lines; a file at the old path exists: {os.path.exists(path)}")
os.close(fd)

case("F4. Файл удалён, пока программа пишет")
path, fd = open_log("f4.log")
p = spawn(fd, "-mode", "steady", "-n", "400", "-interval", "2ms")
time.sleep(0.3)
os.unlink(path)
size_at_unlink = os.fstat(fd).st_size
p.wait()
st = os.fstat(fd)
print(f"exit code {p.returncode}; {report()}")
print(f"visible at the path: {os.path.exists(path)}; links {st.st_nlink}; size through the open "
      f"descriptor grew from {size_at_unlink} to {st.st_size} bytes")
os.close(fd)

case("F5. Усечение до нуля, пока программа пишет: с O_APPEND и без него")
for append in (True, False):
    path, fd = open_log("f5.log", append=append)
    p = spawn(fd, "-mode", "steady", "-n", "400", "-interval", "2ms")
    time.sleep(0.4)
    before_size = os.fstat(fd).st_size
    os.ftruncate(fd, 0)
    p.wait()
    st = os.fstat(fd)
    with open(path, "rb") as f:
        head = f.read(64)
    print(f"O_APPEND {'on ' if append else 'off'}: size before truncation {before_size}, final size {st.st_size}, "
          f"allocated {st.st_blocks * 512} bytes, starts with zero bytes: {head[:8] == bytes(8)}")
    os.close(fd)

case("F6. Вычитать и усечь: сколько записей теряется между чтением и усечением")
for label, args in (("burst, 300000 records", ["-mode", "burst", "-n", "300000", "-size", "100"]),
                    ("1000 records per second", ["-mode", "steady", "-n", "4000", "-interval", "1ms"]),
                    ("100 records per second", ["-mode", "steady", "-n", "600", "-interval", "10ms"])):
    path, fd = open_log("f6.log")
    reader = os.open(path, os.O_RDONLY)
    p = spawn(fd, *args)
    got, truncations, offset = 0, 0, 0
    while True:
        running = p.poll() is None
        while True:
            chunk = os.pread(reader, 262144, offset)
            if not chunk:
                break
            offset += len(chunk)
            got += chunk.count(bytes([10]))
        if offset >= 65536:
            os.ftruncate(fd, 0)   # всё прочитанное уже учтено; усекаем
            truncations += 1
            offset = 0
        if not running:
            break
        time.sleep(0.002)
    with open(REPORT) as f:
        written = json.load(f)["ok"]
    print(f"{label}: written {written}, read {got}, lost {written - got}, truncations {truncations}")
    os.close(reader)
    os.close(fd)

case("F7. Освобождение начала файла без изменения размера (F_PUNCHHOLE)")
path, fd = open_log("f7.log")
p = spawn(fd, "-mode", "burst", "-n", "100000", "-size", "100")
p.wait()
st = os.fstat(fd)
print(f"before: size {st.st_size}, allocated {st.st_blocks * 512}")
hole = (st.st_size // 2) // 4096 * 4096
rw = os.open(path, os.O_RDWR)
try:
    fcntl.fcntl(rw, F_PUNCHHOLE, struct.pack("=IIqq", 0, 0, 0, hole))
    p = spawn(fd, "-mode", "burst", "-n", "10", "-size", "100")
    p.wait()
    st = os.fstat(fd)
    data_start = os.lseek(rw, 0, os.SEEK_DATA)
    tail = lines_of(path)[-1][:12]
    print(f"after punching {hole} bytes and 10 more records: size {st.st_size}, allocated {st.st_blocks * 512}, "
          f"first data at offset {data_start}, last line {tail!r}")
except OSError as error:
    print(f"F_PUNCHHOLE failed: {error}")
os.close(rw)
os.close(fd)

case("F8. Запустивший процесс аварийно завершён, программа продолжает писать в файл")
path, fd = open_log("f8.log")
shell = subprocess.Popen(["/bin/sh", "-c", f'REPORT="{REPORT}" "{CHILD}" -mode steady -n 300 -interval 5ms & '
                          f'echo $!; kill -KILL $$'], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=fd)
# В этом случае в файл направлен только stderr; программа пишет лог именно туда.
pid = int(shell.stdout.readline())
shell.wait()
time.sleep(0.5)
mid = os.fstat(fd).st_size
alive = subprocess.run(["ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
time.sleep(1.5)
print(f"launcher exit status {shell.returncode} (-9 = SIGKILL); child parent pid after that: {alive}; "
      f"file size {mid} → {os.fstat(fd).st_size} bytes; lines {len(lines_of(path))}")
os.close(fd)


def limit_file_size(nbytes, ignore_signal):
    def apply():
        if ignore_signal:
            signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE, (nbytes, nbytes))
    return apply


case("F9. Предел размера файла для процесса (RLIMIT_FSIZE)")
for ignore in (False, True):
    path, fd = open_log("f9.log")
    p = spawn(fd, "-mode", "steady", "-n", "400", "-interval", "2ms", preexec=limit_file_size(4096, ignore))
    p.wait()
    how = f"signal {-p.returncode}" if p.returncode < 0 else f"exit code {p.returncode}"
    print(f"Go program, limit 4096 bytes, SIGXFSZ ignored before start: {'yes' if ignore else 'no '} → "
          f"{how}; file size {os.fstat(fd).st_size}")
    os.close(fd)
if REF and os.access(REF, os.X_OK):
    for ignore in (False, True):
        path, fd = open_log("f9ref.log")
        p = subprocess.Popen([REF, "-c", "/nonexistent-dir/none.conf"], stdin=subprocess.DEVNULL, stdout=fd,
                             stderr=fd, preexec_fn=limit_file_size(16, ignore))
        p.wait()
        how = f"signal {-p.returncode}" if p.returncode < 0 else f"exit code {p.returncode}"
        print(f"reference binary, limit 16 bytes, SIGXFSZ ignored before start: {'yes' if ignore else 'no '} → "
              f"{how}; file size {os.fstat(fd).st_size} (without a limit: exit code 1, 79 bytes)")
        os.close(fd)

case("F12. Предел достигнут, затем файл усечён: возобновляется ли запись")
# Запускающий процесс держит то же открытое описание файла, что и программа.
# reset: усечь; усечь и сбросить общее смещение; усечь через другой дескриптор.
for how in ("truncate only", "truncate and reset the shared offset", "truncate through a newly opened descriptor"):
    path, fd = open_log("f12.log")
    p = spawn(fd, "-mode", "steady", "-n", "3000", "-interval", "1ms", preexec=limit_file_size(65536, False))
    done = False
    start = time.time()
    while p.poll() is None:
        if not done and os.fstat(fd).st_size >= 65536 and time.time() - start > 1.5:
            with open(path, "rb") as f:
                last = f.read().split(bytes([10]))[-1]
            if how == "truncate through a newly opened descriptor":
                other = os.open(path, os.O_WRONLY)
                os.ftruncate(other, 0)
                os.lseek(other, 0, os.SEEK_SET)
                os.close(other)
            else:
                os.ftruncate(fd, 0)
                if how == "truncate and reset the shared offset":
                    os.lseek(fd, 0, os.SEEK_SET)
            done = True
        time.sleep(0.01)
    with open(REPORT) as f:
        r = json.load(f)
    print(f"{how}: unfinished last line at the limit {len(last)} bytes; exit code {p.returncode}; ok {r['ok']}, "
          f"errors {r['errors']}; new lines after truncation {len(lines_of(path))} (errno 27 = EFBIG)")
    os.close(fd)

case("F15. Предел 65536 байт, файл усекается заранее, при 16384 байтах: 3000 записей, 228 КБ")
for how in ("the launcher's own descriptor", "a newly opened descriptor"):
    path, fd = open_log("f15.log")
    reader = os.open(path, os.O_RDONLY)
    other = os.open(path, os.O_WRONLY)
    p = spawn(fd, "-mode", "steady", "-n", "3000", "-interval", "1ms", preexec=limit_file_size(65536, False))
    got, offset, truncations = 0, 0, 0
    while True:
        running = p.poll() is None
        while True:
            chunk = os.pread(reader, 65536, offset)
            if not chunk:
                break
            offset += len(chunk)
            got += chunk.count(bytes([10]))
        if offset >= 16384:
            os.ftruncate(fd if how.startswith("the launcher") else other, 0)
            truncations += 1
            offset = 0
        if not running:
            break
        time.sleep(0.002)
    with open(REPORT) as f:
        r = json.load(f)
    print(f"truncation through {how}: exit code {p.returncode}; written {r['ok']}, errors {r['errors'] or 'none'}, "
          f"read {got}, truncations {truncations}")
    os.close(reader)
    os.close(other)
    os.close(fd)

case("F13. Цена записи после достижения предела: 200000 записей подряд")
for limit in (None, 65536):
    path, fd = open_log("f13.log")
    started = time.time()
    p = spawn(fd, "-mode", "burst", "-n", "200000", "-size", "100",
              preexec=limit_file_size(limit, False) if limit else None)
    p.wait()
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    with open(REPORT) as f:
        r = json.load(f)
    print(f"limit {limit}: exit code {p.returncode}; ok {r['ok']}, errors {r['errors'] or 'none'}, "
          f"all writes {r['totalWriteMs']:.0f} ms, longest {r['maxWriteMs']:.2f} ms, file size {os.fstat(fd).st_size}")
    os.close(fd)

case("F14. Предел задан командной оболочкой перед заменой её программой (ulimit и exec)")
path, fd = open_log("f14.log")
if os.path.exists(REPORT):
    os.remove(REPORT)
p = subprocess.Popen(["/bin/sh", "-c", 'ulimit -f 16; exec "$0" "$@"', CHILD, "-mode", "steady", "-n", "400",
                      "-interval", "2ms"], stdin=subprocess.DEVNULL, stdout=fd, stderr=fd, env={"REPORT": REPORT})
time.sleep(0.3)
command = subprocess.run(["ps", "-o", "comm=", "-p", str(p.pid)], capture_output=True, text=True).stdout.strip()
p.wait()
print(f"process {p.pid} is now: {os.path.basename(command)}; exit code {p.returncode}; "
      f"file size {os.fstat(fd).st_size} (limit 16 blocks = 8192 bytes)")
os.close(fd)

case("F16. Ротация: снять копию файла и усечь его; предел 262144 байта, ротация при 65536")
import ctypes
libc = ctypes.CDLL(None, use_errno=True)


def snapshot_clone(src, dst):
    if libc.clonefile(src.encode(), dst.encode(), 0) != 0:
        raise OSError(ctypes.get_errno(), "clonefile")


def snapshot_copy(src, dst):
    with open(src, "rb") as a, open(dst, "wb") as b:
        b.write(a.read())


def snapshot_topup(src, dst, fd_writer):
    """Скопировать файл, затем дочитывать хвост, пока он не кончится, и сразу
    усечь: между последним чтением и усечением остаётся один системный вызов."""
    reader = os.open(src, os.O_RDONLY)
    out = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    offset = 0
    while True:
        chunk = os.pread(reader, 1 << 20, offset)
        if not chunk:
            os.ftruncate(fd_writer, 0)
            break
        os.write(out, chunk)
        offset += len(chunk)
    os.close(reader)
    os.close(out)


for how, snapshot in (("clonefile", snapshot_clone), ("ordinary copy", snapshot_copy),
                      ("copy with a final top-up read", None)):
    for label, args in (("burst, 300000 records", ["-mode", "burst", "-n", "300000", "-size", "100"]),
                        ("1000 records per second", ["-mode", "steady", "-n", "5000", "-interval", "1ms"])):
        path, fd = open_log("f16.log")
        archive = path + ".1"
        p = spawn(fd, *args, preexec=limit_file_size(262144, False))
        kept, rotations = 0, 0
        while True:
            running = p.poll() is None
            if os.fstat(fd).st_size >= 65536 or not running:
                if os.path.exists(archive):
                    os.remove(archive)
                if snapshot is None:
                    snapshot_topup(path, archive, fd)
                else:
                    snapshot(path, archive)
                    os.ftruncate(fd, 0)
                os.lseek(fd, 0, os.SEEK_SET)
                kept += len(lines_of(archive))
                rotations += 1
            if not running:
                break
            time.sleep(0.002)
        kept += len(lines_of(path))
        with open(REPORT) as f:
            r = json.load(f)
        print(f"{how}, {label}: written {r['ok']}, refused at the limit {sum(r['errors'].values())}, "
              f"kept {kept}, lost in rotation {r['ok'] - kept}, rotations {rotations}")
        os.close(fd)

case("F10. Том ограниченного размера (образ диска на 2 МБ): запись после заполнения")
image, mount = os.path.join(WORK, "cap.dmg"), os.path.join(WORK, "cap")
os.mkdir(mount)
made = subprocess.run(["hdiutil", "create", "-size", "2m", "-fs", "HFS+", "-volname", "wpmcap", image],
                      capture_output=True, text=True)
attached = made.returncode == 0 and subprocess.run(
    ["hdiutil", "attach", "-nobrowse", "-mountpoint", mount, image], capture_output=True, text=True)
if attached and attached.returncode == 0:
    capped = os.path.join(mount, "f10.log")
    fd = os.open(capped, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    p = spawn(fd, "-mode", "burst", "-n", "100000", "-size", "100")
    p.wait()
    print(f"exit code {p.returncode}; {report()} (errno 28 = ENOSPC)")
    print(f"file size {os.fstat(fd).st_size} bytes of 10000000 attempted")
    os.close(fd)
    subprocess.run(["hdiutil", "detach", mount], capture_output=True, text=True)
else:
    print(f"disk image is not available here: {(made.stderr or attached.stderr).strip()[:160]}")
