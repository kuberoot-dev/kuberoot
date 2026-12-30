//go:build !js

package main

import (
	"bufio"
	"fmt"
	"os"
)

// main answers requests from standard input, one JSON document a line, so the
// engine can be tried without a browser.
func main() {
	b := newBench()
	lines := bufio.NewScanner(os.Stdin)
	for lines.Scan() {
		out, err := b.answer(lines.Text())
		if err != nil {
			out = "error: " + err.Error()
		}
		fmt.Println(out)
	}
}
