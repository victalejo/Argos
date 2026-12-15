//go:build linux

package agents

import (
	"bytes"
	"os"
	"strconv"
)

func isAgentProcess(pid int, id string) bool {
	cmd, err := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/cmdline")
	return err == nil && bytes.Contains(cmd, []byte(id))
}
