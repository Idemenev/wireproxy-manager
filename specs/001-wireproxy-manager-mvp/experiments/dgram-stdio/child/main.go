// logchild — минимальная экспериментальная программа. Не является частью
// Wireproxy Manager и не содержит кода wireproxy.
//
// Имитирует то, как Go-программа пишет лог в stderr: одна запись — один вызов
// Write на дескрипторе 2. Записывает в файл отчёта, сколько записей прошло,
// какие ошибки вернула система и сколько длилась самая долгая запись.
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

type report struct {
	PID          int            `json:"pid"`
	GoVersion    string         `json:"goVersion"`
	Mode         string         `json:"mode"`
	Attempted    int            `json:"attempted"`
	OK           int            `json:"ok"`
	Errors       map[string]int `json:"errors"`
	ErrorOrder   []string       `json:"firstErrorsInOrder"`
	FirstErrorAt int            `json:"firstErrorAtWrite"`
	MaxWriteMs   float64        `json:"maxWriteMs"`
	TotalWriteMs float64        `json:"totalWriteMs"`
	FDs          []string       `json:"fds,omitempty"`
	Finished     string         `json:"finished"`
}

var (
	mu  sync.Mutex
	rep = report{Errors: map[string]int{}}
)

var errnoNames = map[syscall.Errno]string{
	syscall.EAGAIN: "EAGAIN", syscall.ENOBUFS: "ENOBUFS", syscall.EMSGSIZE: "EMSGSIZE",
	syscall.ECONNRESET: "ECONNRESET", syscall.EDESTADDRREQ: "EDESTADDRREQ",
	syscall.EPIPE: "EPIPE", syscall.ENOTCONN: "ENOTCONN", syscall.ECONNREFUSED: "ECONNREFUSED",
}

func errName(err error) string {
	var en syscall.Errno
	if errors.As(err, &en) {
		if n, ok := errnoNames[en]; ok {
			return n
		}
		return fmt.Sprintf("errno %d", int(en))
	}
	return err.Error()
}

// recorder пишет в os.Stderr тем же путём, что и пакет log, и запоминает исход.
type recorder struct{}

func (recorder) Write(p []byte) (int, error) {
	start := time.Now()
	n, err := os.Stderr.Write(p)
	ms := float64(time.Since(start).Microseconds()) / 1000
	mu.Lock()
	defer mu.Unlock()
	rep.Attempted++
	rep.TotalWriteMs += ms
	if ms > rep.MaxWriteMs {
		rep.MaxWriteMs = ms
	}
	if err != nil {
		name := errName(err)
		if rep.FirstErrorAt == 0 {
			rep.FirstErrorAt = rep.Attempted
		}
		if rep.Errors[name] == 0 || len(rep.ErrorOrder) < 4 {
			rep.ErrorOrder = append(rep.ErrorOrder, name)
		}
		rep.Errors[name]++
	} else {
		rep.OK++
	}
	return n, err
}

func writeReport(path string) {
	if path == "" {
		return
	}
	mu.Lock()
	data, _ := json.Marshal(rep)
	mu.Unlock()
	tmp := path + ".tmp"
	if os.WriteFile(tmp, data, 0o600) == nil {
		_ = os.Rename(tmp, path)
	}
}

func line(i, size int) []byte {
	s := fmt.Sprintf("line %06d ", i)
	if size > len(s)+1 {
		s += strings.Repeat("x", size-len(s)-1)
	}
	return []byte(s + "\n")
}

func listFDs() []string {
	entries, err := os.ReadDir("/dev/fd")
	if err != nil {
		return []string{"error: " + err.Error()}
	}
	var out []string
	for _, e := range entries {
		fd, err := strconv.Atoi(e.Name())
		if err != nil {
			continue
		}
		kind := "other"
		var st syscall.Stat_t
		if syscall.Fstat(fd, &st) == nil {
			switch st.Mode & syscall.S_IFMT {
			case syscall.S_IFSOCK:
				kind = "socket"
			case syscall.S_IFIFO:
				kind = "pipe"
			case syscall.S_IFREG:
				kind = "file"
			case syscall.S_IFCHR:
				kind = "chardev"
			case syscall.S_IFDIR:
				kind = "dir"
			}
		}
		out = append(out, fmt.Sprintf("%d:%s", fd, kind))
	}
	sort.Slice(out, func(a, b int) bool {
		x, _ := strconv.Atoi(strings.SplitN(out[a], ":", 2)[0])
		y, _ := strconv.Atoi(strings.SplitN(out[b], ":", 2)[0])
		return x < y
	})
	return out
}

func main() {
	mode := flag.String("mode", "burst", "burst | steady | sizes | fragments | fds")
	n := flag.Int("n", 100, "число записей; 0 в режиме steady — без ограничения")
	size := flag.Int("size", 100, "размер записи в байтах")
	sizes := flag.String("sizes", "", "размеры записей через запятую для режима sizes")
	interval := flag.Duration("interval", 50*time.Millisecond, "пауза между записями в режиме steady")
	flag.Parse()

	reportPath := os.Getenv("REPORT")
	rep.PID = os.Getpid()
	rep.GoVersion = runtime.Version()
	rep.Mode = *mode

	// Как в wireproxy: обрабатываются только SIGINT и SIGQUIT.
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGQUIT)
	go func() {
		s := <-sig
		mu.Lock()
		rep.Finished = "signal: " + s.String()
		mu.Unlock()
		writeReport(reportPath)
		os.Exit(0)
	}()

	out := recorder{}
	switch *mode {
	case "burst":
		for i := 1; i <= *n; i++ {
			_, _ = out.Write(line(i, *size))
		}
	case "steady":
		// Как wireguard-go: log.New(...).Printf, одна запись — один Write.
		logger := log.New(out, "DEBUG: ", log.Ldate|log.Ltime)
		last := time.Now()
		for i := 1; *n == 0 || i <= *n; i++ {
			logger.Printf("peer(AbCd…WxYz) - Sending keepalive packet %d", i)
			if time.Since(last) > 200*time.Millisecond {
				writeReport(reportPath)
				last = time.Now()
			}
			time.Sleep(*interval)
		}
	case "sizes":
		for i, s := range strings.Split(*sizes, ",") {
			v, _ := strconv.Atoi(strings.TrimSpace(s))
			_, _ = out.Write(line(i+1, v))
		}
	case "fragments":
		// Так среда выполнения Go печатает панику: несколько Write на одну строку.
		_, _ = out.Write([]byte("panic: fragment one, "))
		_, _ = out.Write([]byte("fragment two, "))
		_, _ = out.Write([]byte("end of line\n"))
	case "fds":
		rep.FDs = listFDs()
	}
	mu.Lock()
	rep.Finished = "completed"
	mu.Unlock()
	writeReport(reportPath)
}
