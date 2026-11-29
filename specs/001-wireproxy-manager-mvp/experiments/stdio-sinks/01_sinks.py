"""Read-only experiments for the FIFO research. Touches only files in its own temp dir.

Runs the reference wireproxy binary only with a nonexistent config path, so it
fails in config parsing, writes one log line and exits. No tunnel, no ports.
"""
import errno
import fcntl
import os
import signal
import socket
import subprocess
import sys
import tempfile
import time

BIN = os.path.expanduser("~/awg-wireproxy/build/wireproxy")
ARGS = [BIN, "-c", "/nonexistent-dir/none.conf"]
tmp = tempfile.mkdtemp(prefix="fifo-research-")


def fill(fd, chunk):
    """Write chunk repeatedly to a non-blocking fd until it would block."""
    total = 0
    data = b"x" * chunk
    while True:
        try:
            total += os.write(fd, data)
        except BlockingIOError:
            return total
        except OSError as e:
            return f"{total} then {errno.errorcode.get(e.errno, e.errno)}"


def nonblock(fd):
    fcntl.fcntl(fd, fcntl.F_SETFL, fcntl.fcntl(fd, fcntl.F_GETFL) | os.O_NONBLOCK)


print("== E1. capacity before a write would block ==")
for chunk in (1, 100, 512, 4096, 16384, 65536):
    r, w = os.pipe()
    nonblock(w)
    cap_pipe = fill(w, chunk)
    os.close(r)
    os.close(w)
    path = os.path.join(tmp, f"cap-{chunk}")
    os.mkfifo(path, 0o600)
    fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)
    cap_fifo = fill(fd, chunk)
    os.close(fd)
    print(f"  chunk {chunk:>6} B: anonymous pipe {cap_pipe} B, FIFO {cap_fifo} B")

print("== E2. FIFO semantics ==")
path = os.path.join(tmp, "sem")
os.mkfifo(path, 0o600)
rd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
wr = os.open(path, os.O_WRONLY)
os.close(rd)
old = signal.signal(signal.SIGPIPE, signal.SIG_IGN)
try:
    os.write(wr, b"line\n")
    print("  write-only end, reader closed: write succeeded")
except OSError as e:
    print(f"  write-only end, reader closed: {errno.errorcode[e.errno]} (SIGPIPE would be raised)")
os.close(wr)
rw = os.open(path, os.O_RDWR)
n = os.write(rw, b"kept while no reader\n")
print(f"  read-write end, no other reader: wrote {n} B without error")
rd2 = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
print(f"  new reader opened later reads: {os.read(rd2, 100)!r}")
os.close(rd2)
os.close(rw)
signal.signal(signal.SIGPIPE, old)


def describe(rc):
    return f"signal {-rc} ({signal.Signals(-rc).name})" if rc < 0 else f"exit code {rc}"


def run(stderr_fd, restore=True, timeout=5):
    p = subprocess.Popen(ARGS, stdin=subprocess.DEVNULL, stdout=stderr_fd,
                         stderr=stderr_fd, env={}, restore_signals=restore)
    try:
        return describe(p.wait(timeout=timeout)), p
    except subprocess.TimeoutExpired:
        return "still running (blocked)", p


print("== E3. reference binary, stderr is a pipe whose reader is closed ==")
for restore, label in ((True, "SIGPIPE default"), (False, "SIGPIPE ignored by parent")):
    r, w = os.pipe()
    os.close(r)
    res, _ = run(w, restore)
    os.close(w)
    print(f"  {label}: {res}")
r, w = os.pipe()
res, _ = run(w)
os.close(w)
print(f"  control, reader alive: {res}; output: {os.read(r, 300)!r}")
os.close(r)

print("== E4. reference binary, stderr is a FIFO opened read-write, no reader ==")
path = os.path.join(tmp, "ref")
os.mkfifo(path, 0o600)
rw = os.open(path, os.O_RDWR)
res, _ = run(rw)
print(f"  result: {res}")
rd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
print(f"  reader opened afterwards gets: {os.read(rd, 300)!r}")
os.close(rd)

print("== E6. reference binary, stderr is a full FIFO (blocking write) ==")
flags = fcntl.fcntl(rw, fcntl.F_GETFL)
nonblock(rw)
filled = fill(rw, 100)
fcntl.fcntl(rw, fcntl.F_SETFL, flags)
t0 = time.time()
res, p = run(rw, timeout=3)
print(f"  FIFO pre-filled with {filled} B; after 3 s: {res}")
rd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
drained = 0
while True:
    try:
        b = os.read(rd, 65536)
    except BlockingIOError:
        if p.poll() is not None:
            break
        time.sleep(0.05)
        continue
    if not b:
        break
    drained += len(b)
    if p.poll() is not None and drained > filled:
        break
print(f"  after a reader drained {drained} B: {describe(p.wait(timeout=5))}, blocked for {time.time() - t0:.1f} s")
os.close(rd)
os.close(rw)

print("== E5. unix datagram socketpair ==")
a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
print(f"  SO_SNDBUF {a.getsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF)} B, SO_RCVBUF {b.getsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF)} B")
a.setblocking(False)
sent = 0
err = None
try:
    while True:
        a.send(b"x" * 100)
        sent += 1
except OSError as e:
    err = errno.errorcode.get(e.errno, e.errno)
print(f"  receiver not reading: {sent} datagrams of 100 B accepted, then {err}")
for size in (2048, 2049, 8192, 65536):
    c, d = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
    try:
        c.send(b"x" * size)
        r_ = "ok"
    except OSError as e:
        r_ = errno.errorcode.get(e.errno, e.errno)
    print(f"  one datagram of {size} B: {r_}")
    c.close()
    d.close()
a.close()
b.close()
a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
b.close()
old = signal.signal(signal.SIGPIPE, signal.SIG_IGN)
try:
    a.send(b"line\n")
    print("  peer closed: send succeeded")
except OSError as e:
    print(f"  peer closed: send fails with {errno.errorcode.get(e.errno, e.errno)}")
signal.signal(signal.SIGPIPE, old)
res, _ = run(a.fileno())
print(f"  reference binary, stderr is a datagram socket with closed peer: {res}")
a.close()
a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
res, _ = run(a.fileno())
b.setblocking(False)
got = []
try:
    while True:
        got.append(b.recv(4096))
except BlockingIOError:
    pass
print(f"  reference binary, datagram socket with live peer: {res}; datagrams: {got!r}")
a.close()
b.close()

print("== E7. unix stream socketpair with closed peer ==")
a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
b.close()
res, _ = run(a.fileno())
print(f"  reference binary: {res}")
a.close()

for root, dirs, files in os.walk(tmp, topdown=False):
    for f in files:
        os.unlink(os.path.join(root, f))
    os.rmdir(root)
print("temp dir removed")
