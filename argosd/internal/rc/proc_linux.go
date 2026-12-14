//go:build linux

package rc

import (
	"bytes"
	"os"
	"strconv"
	"strings"
)

// ProcSessionCounter counts the descendants of mainPID whose command line
// carries `--sdk-url`: that is how remote-control launches each Claude Code
// session it serves.
func ProcSessionCounter(mainPID int) int {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return 0
	}
	parent := map[int]int{}
	for _, e := range entries {
		pid, err := strconv.Atoi(e.Name())
		if err != nil {
			continue
		}
		stat, err := os.ReadFile("/proc/" + e.Name() + "/stat")
		if err != nil {
			continue
		}
		// Format: pid (comm) state ppid ... ; comm may contain spaces/parens.
		i := bytes.LastIndexByte(stat, ')')
		if i < 0 {
			continue
		}
		f := strings.Fields(string(stat[i+1:]))
		if len(f) < 2 {
			continue
		}
		if pp, err := strconv.Atoi(f[1]); err == nil {
			parent[pid] = pp
		}
	}
	isDescendant := func(pid int) bool {
		for hops := 0; hops < 64 && pid > 1; hops++ {
			pid = parent[pid]
			if pid == mainPID {
				return true
			}
		}
		return false
	}
	n := 0
	for pid := range parent {
		if !isDescendant(pid) {
			continue
		}
		cmd, err := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/cmdline")
		if err == nil && bytes.Contains(cmd, []byte("--sdk-url")) {
			n++
		}
	}
	return n
}
