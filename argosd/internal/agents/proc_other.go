//go:build !linux

package agents

import (
	"os/exec"
	"strconv"
	"strings"
)

func isAgentProcess(pid int, id string) bool {
	out, err := exec.Command("ps", "-o", "args=", "-p", strconv.Itoa(pid)).Output()
	return err == nil && strings.Contains(string(out), id)
}
