#!/usr/bin/env python3
"""Эксперименты к замечанию C-03: проверка файлов по открытому дескриптору.

Минимальная изолированная программа. Не является частью Wireproxy Manager.
Запуск: python3 -I files.py <рабочий каталог>
Файлы искусственные и создаются в рабочем каталоге.
"""
import ctypes
import hashlib
import os
import stat
import subprocess
import sys

WORK = sys.argv[1]
libc = ctypes.CDLL(None, use_errno=True)
libc.acl_get_fd_np.restype = ctypes.c_void_p
ACL_TYPE_EXTENDED = 0x100


def case(title):
    print(f"\n== {title} ==")


def put(name, text, mode=0o600):
    path = os.path.join(WORK, name)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)
    return path


def has_acl(fd):
    acl = libc.acl_get_fd_np(fd, ACL_TYPE_EXTENDED)
    if acl:
        libc.acl_free(ctypes.c_void_p(acl))
    return bool(acl)


def describe(fd):
    st = os.fstat(fd)
    return (f"regular file: {stat.S_ISREG(st.st_mode)}, owner is the current user: {st.st_uid == os.getuid()}, "
            f"mode {stat.S_IMODE(st.st_mode):o}, group/other access bits: {bool(st.st_mode & 0o077)}, "
            f"ACL present: {has_acl(fd)}")


case("Q1. Символическая ссылка: проверяется и читается файл, который фактически открыт")
real = put("real.conf", "first target\n")
other = put("other.conf", "second target\n", 0o644)
link = os.path.join(WORK, "link.conf")
os.symlink(real, link)
fd = os.open(link, os.O_RDONLY)
identity = (os.fstat(fd).st_dev, os.fstat(fd).st_ino)
print(f"opened through the link: {describe(fd)}")
os.remove(link)
os.symlink(other, link)                    # цель ссылки подменена после открытия
same = (os.fstat(fd).st_dev, os.fstat(fd).st_ino) == identity
print(f"link now points to another file; the open descriptor still refers to the first one: {same}; "
      f"content read from it: {os.read(fd, 100)!r}")
again = os.open(link, os.O_RDONLY)
print(f"opening the path again gives a different file: "
      f"{(os.fstat(again).st_dev, os.fstat(again).st_ino) != identity}; {describe(again)}")
os.close(fd)
os.close(again)

case("Q2. Права 0600, но доступ открыт списком ACL")
path = put("acl.conf", "content\n")
fd = os.open(path, os.O_RDONLY)
print(f"before: {describe(fd)}")
r = subprocess.run(["chmod", "+a", "everyone allow read", path], capture_output=True, text=True)
print(f"chmod +a exit code {r.returncode}; after: {describe(fd)}")
os.close(fd)

case("Q3. Изменение файла после чтения и во время чтения")
path = put("change.conf", "A" * 4096)
fd = os.open(path, os.O_RDONLY)
before = os.fstat(fd)
content = os.pread(fd, 1 << 20, 0)
with open(path, "w") as f:                 # файл переписан на месте после чтения
    f.write("B" * 4096)
after = os.fstat(fd)
print(f"content held in memory is unchanged: {content == b'A' * 4096}; "
      f"the change is visible through the descriptor: size or modification time differs: "
      f"{(before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns)}; "
      f"second read differs from the first: "
      f"{hashlib.sha256(os.pread(fd, 1 << 20, 0)).digest() != hashlib.sha256(content).digest()}")
os.close(fd)
os.rename(put("new.conf", "replacement\n"), path)      # файл заменён переименованием
fd2 = os.open(path, os.O_RDONLY)
print(f"file replaced by rename: identity at the path changed: "
      f"{(os.fstat(fd2).st_dev, os.fstat(fd2).st_ino) != (before.st_dev, before.st_ino)}")
os.close(fd2)

case("Q4. Не обычный файл по пути конфигурации")
fifo = os.path.join(WORK, "pipe.conf")
os.mkfifo(fifo, 0o600)
fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)        # без O_NONBLOCK открытие ждало бы пишущего
print(f"named pipe opened without waiting: {describe(fd)}")
os.close(fd)
fd = os.open(WORK, os.O_RDONLY)
print(f"directory: {describe(fd)}")
os.close(fd)
