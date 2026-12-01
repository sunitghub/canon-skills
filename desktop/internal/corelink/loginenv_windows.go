//go:build windows

package corelink

import (
	"os"
	"syscall"
)

// Launcher is the installed shim the app runs to start core (it starts Git Bash).
const Launcher = "canon.cmd"

// LoginEnv is this process's environment: an Explorer or Start-menu launch already gets the user's PATH.
func LoginEnv() []string { return os.Environ() }

const (
	createNewProcessGroup = 0x00000200
	createNoWindow        = 0x08000000
)

// detached runs the launcher in its own process group with no console window, so Quit never reaches canon.
func detached() *syscall.SysProcAttr {
	return &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNewProcessGroup | createNoWindow}
}

func executableMode(os.FileInfo) bool { return true }

// terminate ends the launcher; Windows has no SIGTERM to deliver to it.
func terminate(p *os.Process) { _ = p.Kill() }
