// panicchild — минимальная экспериментальная программа. Не является частью
// Wireproxy Manager и не содержит кода wireproxy.
//
// Аварийно завершается с сообщением из нескольких строк, вторая из которых
// начинается как запись пакета log. Показывает, какими вызовами записи среда
// выполнения Go выводит такое сообщение.
package main

import "os"

func main() {
	secret := "ARTIFICIAL-not-a-real-secret"
	if len(os.Args) > 1 {
		secret = os.Args[1]
	}
	panic("first line\n2026/11/30 10:00:00 second line with " + secret + " inside\nthird line")
}
