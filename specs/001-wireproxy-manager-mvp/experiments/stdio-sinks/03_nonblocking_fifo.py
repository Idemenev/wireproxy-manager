"""E11: reference binary with stderr = completely full FIFO in non-blocking mode."""
import fcntl, os, signal, subprocess, tempfile, time
print("== E11. reference binary, stderr is a completely full FIFO in non-blocking mode ==")
BIN = os.path.expanduser("~/awg-wireproxy/build/wireproxy")
ARGS = [BIN, "-c", "/nonexistent-dir/none.conf"]
tmp = tempfile.mkdtemp(prefix="fifo-research-")
path = os.path.join(tmp, "nb")
os.mkfifo(path, 0o600)
rw = os.open(path, os.O_RDWR | os.O_NONBLOCK)
filled = 0
for chunk in (4096, 100, 1):
    while True:
        try:
            filled += os.write(rw, b"x" * chunk)
        except BlockingIOError:
            break
print(f"FIFO filled with {filled} B; O_NONBLOCK set on the descriptor given to the child:",
      bool(fcntl.fcntl(rw, fcntl.F_GETFL) & os.O_NONBLOCK))
p = subprocess.Popen(ARGS, stdin=subprocess.DEVNULL, stdout=rw, stderr=rw, env={})
try:
    rc = p.wait(timeout=3)
    print("result:", f"signal {-rc}" if rc < 0 else f"exit code {rc}", "(write did not block)")
except subprocess.TimeoutExpired:
    print("result: still running after 3 s (goroutine parked waiting for the FIFO to become writable)")
    rd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    t0 = time.time(); n = 0
    while p.poll() is None and time.time() - t0 < 5:
        try: n += len(os.read(rd, 65536))
        except BlockingIOError: time.sleep(0.01)
    print(f"after draining {n} B: exit code {p.wait(timeout=5)}")
    os.close(rd)
os.close(rw); os.unlink(path); os.rmdir(tmp)
