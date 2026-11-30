// recchild — минимальная экспериментальная программа. Не является частью
// Wireproxy Manager и не содержит кода wireproxy.
//
// Пишет в stderr теми же способами, какими это делает программа на Go:
// пакетом log (как эталонная сборка в рабочем режиме), пакетом fmt, через
// буферизующий писатель, встроенной функцией println и через аварийное
// завершение (panic). Секрет в записях — искусственный, передаётся параметром.
package main

import (
	"bufio"
	"flag"
	"fmt"
	"log"
	"os"
	"strconv"
	"strings"
	"sync"
)

func main() {
	mode := flag.String("mode", "log", "")
	n := flag.Int("n", 10, "число записей")
	size := flag.Int("size", 100, "длина заполнителя в записи")
	workers := flag.Int("workers", 1, "число горутин")
	sizes := flag.String("sizes", "", "длины заполнителя через запятую")
	secret := flag.String("secret", "", "искусственный секрет")
	chunk := flag.Int("chunk", 64, "размер буфера bufio или куска")
	flag.Parse()

	// Те же два вида журналов, что в эталонной сборке: стандартный журнал
	// пакета log и журнал с префиксом уровня, датой и временем.
	std := log.New(os.Stderr, "", log.LstdFlags)
	dbg := log.New(os.Stderr, "DEBUG: ", log.Ldate|log.Ltime)

	switch *mode {
	case "log": // записи пакета log из нескольких горутин одновременно
		pad := strings.Repeat("x", *size)
		var wg sync.WaitGroup
		for w := 0; w < *workers; w++ {
			wg.Add(1)
			go func(w int) {
				defer wg.Done()
				for i := 0; i < *n; i++ {
					dbg.Printf("worker %03d record %06d %s end-of-record", w, i, pad)
				}
			}(w)
		}
		wg.Wait()

	case "sizes": // записи пакета log заданной длины
		for i, s := range strings.Split(*sizes, ",") {
			v, _ := strconv.Atoi(s)
			std.Printf("record %d %s end-of-record", i+1, strings.Repeat("x", v))
		}

	case "multiline": // одна запись пакета log из трёх строк
		dbg.Printf("first line\nsecond line password=%s\nthird line", *secret)

	case "println": // запись без заголовка одним вызовом Write
		fmt.Fprintln(os.Stderr, "Config OK")

	case "pieces": // одна строка тремя вызовами Write, секрет разрезан посередине
		half := len(*secret) / 2
		dbg.Printf("record before")
		os.Stderr.WriteString("DEBUG: 2026/11/30 10:00:00 peer credentials ")
		os.Stderr.WriteString((*secret)[:half])
		os.Stderr.WriteString((*secret)[half:] + " accepted\n")
		dbg.Printf("record after")

	case "bufio": // поток строк через буфер: границы записи не совпадают со строками
		w := bufio.NewWriterSize(os.Stderr, *chunk)
		for i := 0; i < *n; i++ {
			fmt.Fprintf(w, "DEBUG: 2026/11/30 10:%02d:%02d peer %d credentials %s accepted\n",
				(i/60)%60, i%60, i, *secret)
		}
		w.Flush()

	case "chunks": // тот же поток кусками фиксированной длины, ошибки записи игнорируются
		var stream strings.Builder
		for i := 0; i < *n; i++ {
			fmt.Fprintf(&stream, "DEBUG: 2026/11/30 10:%02d:%02d peer %d credentials %s accepted\n",
				(i/60)%60, i%60, i, *secret)
		}
		data := []byte(stream.String())
		for len(data) > 0 {
			k := min(*chunk, len(data))
			os.Stderr.Write(data[:k])
			data = data[k:]
		}

	case "builtin": // встроенная функция println среды выполнения
		println("runtime print credentials", *secret, "accepted")

	case "panic": // аварийное завершение с секретом в сообщении
		dbg.Printf("record before panic")
		panic("fatal state: credentials " + *secret + " rejected")
	}
}
