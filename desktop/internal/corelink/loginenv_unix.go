//go:build !windows

package corelink

import (
	"context"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"
)

// Launcher is the installed command the app runs to start core.
const Launcher = "canon"

// envMark brackets the env listing, so whatever the user's rc files print around it is ignored.
const envMark = "__CANON_DESKTOP_ENV__"

// LoginEnv is the user's interactive login-shell environment ($SHELL -l -i), so a Dock or Finder launch, which gets
// launchd's bare PATH, still finds canon, claude and git: zsh reads ~/.zshrc, where installers put PATH, only when
// interactive. On any failure it falls back to this process's env.
func LoginEnv() []string {
	shell := os.Getenv("SHELL")
	if shell == "" {
		shell = "/bin/zsh"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	script := "printf '\\n%s\\n' " + envMark + "; env; printf '\\n%s\\n' " + envMark
	out, err := exec.CommandContext(ctx, shell, "-l", "-i", "-c", script).Output() // #nosec G204 G702 -- the user's own login shell, fixed args: reading its env is the point
	if err != nil {
		return os.Environ()
	}
	parts := strings.Split(string(out), "\n"+envMark+"\n")
	if len(parts) < 3 {
		return os.Environ()
	}
	var env []string
	for _, line := range strings.Split(parts[1], "\n") {
		if k, _, ok := strings.Cut(line, "="); ok && k != "" && !strings.ContainsAny(k, " \t") {
			env = append(env, line)
		}
	}
	if envValue(env, "PATH") == "" {
		return os.Environ()
	}
	return env
}

// detached puts the launcher in its own session, so Quit (or a signal to the app) never reaches canon.
func detached() *syscall.SysProcAttr { return &syscall.SysProcAttr{Setsid: true} }

func executableMode(fi os.FileInfo) bool { return fi.Mode().Perm()&0o111 != 0 }

// terminate sends SIGTERM, which canon traps to stop the board it started; SIGKILL would orphan the board.
func terminate(p *os.Process) { _ = p.Signal(syscall.SIGTERM) }
