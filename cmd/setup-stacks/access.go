package main

import (
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// accessHint ends the blocked: line the repository read-access check prints (SI-FR-12, internal/installer/access.go).
const accessHint = "; run machine's git-access.sh --role personal --skip repo,repos"

// accessSkip is added to the installer's own git-access.sh run so it clones no repositories: a stack asks for its
// repos itself (ST568, OC22 stop point 3; machine MC-FR-18 does the same for setup).
const accessSkip = "--skip repo,repos"

// accessLabel is printed before git-access.sh runs at a terminal (SI-FR-12, ST568).
const accessLabel = "access: running git-access.sh --role personal " + accessSkip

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

// accessRun is one git-access.sh run a plan's blocked: lines ask for (SI-FR-12): the line to print before it, its
// argv, and missing when machine's script is in neither place.
type accessRun struct {
	label   string
	argv    []string
	missing bool
}

// accessRuns lists the runs the blocked: lines ask for, each once, in plan order. A repository read-access line
// asks for machine's git-access.sh --role personal --skip repo,repos. A line with "run: bash <path> <args>" (ST544) asks for exactly
// that: the path and args as printed, nothing added, and only when the path ends in git-access.sh.
func accessRuns(lines []string, clone string) []accessRun {
	var runs []accessRun
	seen := map[string]bool{}
	add := func(r accessRun) {
		if key := strings.Join(r.argv, "\x00"); !seen[key] {
			seen[key] = true
			runs = append(runs, r)
		}
	}
	for _, l := range lines {
		if strings.HasPrefix(l, "blocked: cannot read ") && strings.HasSuffix(l, accessHint) {
			script, ok := accessScript(clone)
			add(accessRun{label: accessLabel, argv: []string{script, "--role", "personal", "--skip", "repo,repos"}, missing: !ok})
		} else if path, args, ok := printedRun(l); ok {
			argv := append([]string{"bash", path}, args...)
			add(accessRun{label: "access: running " + strings.Join(argv, " "), argv: argv})
		}
	}
	return runs
}

// printedRun reads the "run: bash <path> <args>" hint of a blocked: line (ST544). ok is false unless the path's
// last element is git-access.sh: any other script named in a hint is never run.
func printedRun(line string) (path string, args []string, ok bool) {
	if !strings.HasPrefix(line, "blocked:") {
		return "", nil, false
	}
	_, rest, found := strings.Cut(line, "run: bash ")
	fields := strings.Fields(rest)
	if !found || len(fields) == 0 || filepath.Base(fields[0]) != "git-access.sh" {
		return "", nil, false
	}
	return fields[0], fields[1:], true
}

// runAccess runs argv with this terminal attached, so git-access.sh's prompts reach the owner, and waits. Its exit
// status is not the answer: the access check runs again after it. Only a failure to start is an error.
func runAccess(argv []string, stdout, stderr io.Writer) error {
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, stdout, stderr
	err := cmd.Run()
	if _, exited := err.(*exec.ExitError); exited {
		return nil
	}
	return err
}
