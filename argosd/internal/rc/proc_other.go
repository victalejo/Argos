//go:build !linux

package rc

// ProcSessionCounter needs /proc; elsewhere (macOS dev builds) it reports none.
func ProcSessionCounter(mainPID int) int { return 0 }
