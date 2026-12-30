//go:build js

package main

import "syscall/js"

// main offers kuberootLab(request) to the page: JSON in, JSON out, or an
// Error.
func main() {
	b := newBench()
	js.Global().Set("kuberootLab", js.FuncOf(func(_ js.Value, args []js.Value) any {
		out, err := b.answer(args[0].String())
		if err != nil {
			return js.Global().Get("Error").New(err.Error())
		}
		return out
	}))
	js.Global().Call("dispatchEvent", js.Global().Get("Event").New("kuberoot-lab-ready"))
	select {}
}
