package devices

// Reading is a device read once: each point's value, by name. It stands here
// because the file it comes from is the Modbus client, which the labs leave
// out (go build -overlay); decode.go and route.go are built as they are.
type Reading map[string]float64
