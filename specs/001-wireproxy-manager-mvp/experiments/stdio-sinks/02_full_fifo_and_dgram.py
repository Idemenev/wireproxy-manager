"""Follow-up experiments: truly full FIFO, blocking datagram socket, larger socket buffers."""
import errno
import fcntl
import os
import signal
import socket
import subprocess
import tempfile
import threading
import time

BIN = os.path.expanduser("~/awg-wireproxy/build/wireproxy")
ARGS = [BIN, "-c", "/nonexistent-dir/none.conf"]
tmp = tempfile.mkdtemp(prefix="fifo-research-")


def describe(rc):
    return f"signal {-rc} ({signal.Signals(-rc).name})" if rc < 0 else f"exit code {rc}"


def run(fd):
    return subprocess.Popen(ARGS, stdin=subprocess.DEVNULL, stdout=fd, stderr=fd, env={})


print("== E6b. reference binary, stderr is a completely full FIFO ==")
path = os.path.join(tmp, "full")
os.mkfifo(path, 0o600)
rw = os.open(path, os.O_RDWR)
flags = fcntl.fcntl(rw, fcntl.F_GETFL)
fcntl.fcntl(rw, fcntl.F_SETFL, flags | os.O_NONBLOCK)
filled = 0
for chunk in (4096, 100, 1):
    while True:
        try:
            filled += os.write(rw, b"x" * chunk)
        except BlockingIOError:
            break
fcntl.fcntl(rw, fcntl.F_SETFL, flags)
print(f"  FIFO filled with {filled} B")
p = run(rw)
time.sleep(3)
print(f"  after 3 s: {'still running, blocked in write' if p.poll() is None else describe(p.returncode)}")
rd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
t0 = time.time()
drained = 0
while p.poll() is None and time.time() - t0 < 5:
    try:
        drained += len(os.read(rd, 65536))
    except BlockingIOError:
        time.sleep(0.01)
print(f"  reader drained {drained} B; process then finished with {describe(p.wait(timeout=5))} after {time.time() - t0:.2f} s")
os.close(rd)
os.close(rw)

print("== E8. blocking datagram socket, receiver alive but not reading ==")
a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
result = {}


def sender():
    n = 0
    try:
        for _ in range(200):
            a.send(b"x" * 100)
            n += 1
        result["r"] = f"all {n} sends returned"
    except OSError as e:
        result["r"] = f"{n} sends ok, then {errno.errorcode.get(e.errno, e.errno)}"


t = threading.Thread(target=sender, daemon=True)
t.start()
t.join(3)
print(f"  blocking mode: {'sender thread is blocked' if t.is_alive() else result['r']}")
if t.is_alive():
    b.setblocking(False)
    try:
        while True:
            b.recv(4096)
    except BlockingIOError:
        pass
    t.join(2)
a.close()
b.close()

print("== E8b. reference binary, blocking datagram socket whose receive queue is full ==")
a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
a.setblocking(False)
n = 0
try:
    while True:
        a.send(b"x" * 100)
        n += 1
except OSError as e:
    print(f"  queue filled with {n} datagrams ({errno.errorcode.get(e.errno, e.errno)})")
a.setblocking(True)
p = run(a.fileno())
try:
    print(f"  result: {describe(p.wait(timeout=3))}")
except subprocess.TimeoutExpired:
    print("  result: still running, blocked in write")
    p.kill()
    p.wait()
a.close()
b.close()

print("== E9. raising datagram socket buffers ==")
a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
for snd in (65536 + 4096, 131072):
    try:
        a.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, snd)
        got = a.getsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF)
    except OSError as e:
        got = errno.errorcode.get(e.errno, e.errno)
    print(f"  SO_SNDBUF requested {snd}: now {got}")
for rcv in (1 << 20, 4 << 20):
    try:
        b.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, rcv)
        got = b.getsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF)
    except OSError as e:
        got = errno.errorcode.get(e.errno, e.errno)
    print(f"  SO_RCVBUF requested {rcv}: now {got}")
for size in (65536, 70000):
    try:
        a.send(b"x" * size)
        r = f"ok, received {len(b.recv(200000))} B"
    except OSError as e:
        r = errno.errorcode.get(e.errno, e.errno)
    print(f"  one datagram of {size} B: {r}")
a.setblocking(False)
n = 0
try:
    while True:
        a.send(b"x" * 100)
        n += 1
except OSError as e:
    print(f"  receiver not reading: {n} datagrams of 100 B queued, then {errno.errorcode.get(e.errno, e.errno)}")
a.close()
b.close()

print("== E10. after the peer of a datagram socket is gone, repeated writes ==")
a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
b.close()
errs = []
old = signal.signal(signal.SIGPIPE, signal.SIG_IGN)
for _ in range(3):
    try:
        a.send(b"line\n")
        errs.append("ok")
    except OSError as e:
        errs.append(errno.errorcode.get(e.errno, e.errno))
signal.signal(signal.SIGPIPE, old)
print(f"  three consecutive sends: {errs}")
a.close()

for root, dirs, files in os.walk(tmp, topdown=False):
    for f in files:
        os.unlink(os.path.join(root, f))
    os.rmdir(root)
print("temp dir removed")
