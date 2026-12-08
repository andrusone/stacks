package main

import (
	"io"
	"os"
	"os/exec"
	"path/filepath"
)

// accessHint ends the blocked: line the repository read-access check prints (SI-FR-12, internal/installer/access.go).
const accessHint = "; run machine's git-access.sh --role personal"

// accessLabel is printed before git-access.sh runs at a terminal (SI-FR-12).
const accessLabel = "access: running git-access.sh --role personal"

// accessNotFound is the blocked: line when git-access.sh is in neither place (SI-FR-12).
const accessNotFound = "blocked: git-access.sh not found; clone andrusone/machine beside this clone or set GIT_ACCESS_SH"

// accessTerminal reports whether stdin and stdout are both a terminal (SI-FR-12). A variable so a test can fake one.
var accessTerminal = func() bool { return isTerminal(os.Stdin) && isTerminal(os.Stdout) }

// isTerminal is true for a character device that is not /dev/null, which is how a terminal looks to Go's standard library.
func isTerminal(f *os.File) bool {
	fi, err := f.Stat()
	if err != nil || fi.Mode()&os.ModeCharDevice == 0 {
		return false
	}
	null, err := os.Stat(os.DevNull)
	return err != nil || !os.SameFile(fi, null)
}

// accessScript is the git-access.sh to run: GIT_ACCESS_SH when it is set, else machine's copy beside the stacks
// clone (SI-FR-12). ok is false when that path is not an existing file.
func accessScript(clone string) (path string, ok bool) {
	path = os.Getenv("GIT_ACCESS_SH")
	if path == "" {
		path = filepath.Join(clone, "..", "machine", "tools", "git-access", "git-access.sh")
	}
	fi, err := os.Stat(path)
	return path, err == nil && !fi.IsDir()
}

// runAccess runs git-access.sh --role personal with this terminal attached, so its prompts reach the owner, and
// waits. Its exit status is not the answer: the access check runs again after it. Only a failure to start is an error.
func runAccess(script string, stdout, stderr io.Writer) error {
	cmd := exec.Command(script, "--role", "personal")
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, stdout, stderr
	err := cmd.Run()
	if _, exited := err.(*exec.ExitError); exited {
		return nil
	}
	return err
}
