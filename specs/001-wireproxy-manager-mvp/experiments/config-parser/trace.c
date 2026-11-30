// Минимальная экспериментальная библиотека. Не является частью Wireproxy
// Manager. Подставляется в процесс через DYLD_INSERT_LIBRARIES и записывает
// пути всех файлов, которые процесс открывает (open, openat), в файл из
// переменной WPM_TRACE. Поведение процесса не меняет.
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = \
    { (const void *)(unsigned long)&_replacement, (const void *)(unsigned long)&_replacee };

static void record(const char *path, int flags) {
    const char *out = getenv("WPM_TRACE");
    if (!out || !path) return;
    int fd = open(out, O_WRONLY | O_APPEND | O_CREAT, 0600);
    if (fd < 0) return;
    char line[2048];
    int n = snprintf(line, sizeof line, "%s %s\n", (flags & (O_WRONLY | O_RDWR)) ? "write" : "read", path);
    if (n > 0) write(fd, line, (size_t)n);
    close(fd);
}

int traced_open(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) { va_list a; va_start(a, flags); mode = (mode_t)va_arg(a, int); va_end(a); }
    const char *out = getenv("WPM_TRACE");
    if (!out || strcmp(path, out) != 0) record(path, flags);
    return open(path, flags, mode);
}

int traced_openat(int dirfd, const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) { va_list a; va_start(a, flags); mode = (mode_t)va_arg(a, int); va_end(a); }
    record(path, flags);
    return openat(dirfd, path, flags, mode);
}

DYLD_INTERPOSE(traced_open, open)
DYLD_INTERPOSE(traced_openat, openat)
