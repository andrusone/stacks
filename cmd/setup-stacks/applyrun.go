package main

import (
	"fmt"
	"io"
	"os/exec"
	"strings"

	"stacks/internal/installer"
	"stacks/internal/record"
	"stacks/internal/stack"
)

// applyRun is --stack <name> --apply (SI-FR-07): the preflight, the installed records, the commit of the
// clone, then installer.Apply with the env's commands. It prints every line and exits 1 on any error.
func applyRun(stdout, stderr io.Writer, e env, s stack.Stack) int {
	if err := installer.Preflight(e.Pre); err != nil {
		fmt.Fprintln(stderr, err)
		return 1
	}
	defer installer.Release(e.Pre.LockPath)
	installed, err := record.List(e.Cfg.RecordsDir)
	if err != nil {
		fmt.Fprintf(stderr, "error: cannot read the installed records in %s: %v\n", e.Cfg.RecordsDir, err)
		return 1
	}
	head, err := e.Exec("", "git", "-C", e.Cfg.CloneDir, "rev-parse", "HEAD")
	if err != nil {
		fmt.Fprintf(stderr, "error: cannot read the commit of %s: %s\n", e.Cfg.CloneDir, strings.TrimSpace(head))
		return 1
	}
	commit := strings.TrimSpace(head)
	lines, err := installer.Apply(e.Cfg, e.Exec, s, installed, commit)
	if err != nil && accessBlocked(lines) && accessTerminal() {
		lines, err = clearAccess(stdout, stderr, e, s, installed, commit)
	}
	for _, line := range lines {
		fmt.Fprintln(stdout, line)
	}
	if err != nil {
		fmt.Fprintln(stderr, err)
		return 1
	}
	return 0
}

// accessBlocked reports whether the plan's blocked: lines include one from the repository read-access check.
func accessBlocked(lines []string) bool {
	for _, l := range lines {
		if strings.HasPrefix(l, "blocked: cannot read ") && strings.HasSuffix(l, accessHint) {
			return true
		}
	}
	return false
}

// clearAccess is the terminal path of a blocked access check (SI-FR-12): it runs git-access.sh --role personal
// with the terminal attached, then apply again, which tests access again before any change. The first plan's
// blocked: lines are not printed; if access still fails, the second plan's lines are the answer.
func clearAccess(stdout, stderr io.Writer, e env, s stack.Stack, installed []record.Record, commit string) ([]string, error) {
	script, ok := accessScript(e.Cfg.CloneDir)
	if !ok {
		return []string{accessNotFound}, fmt.Errorf("error: %s is blocked: fix the blocked: lines, then run --apply again", s.Name)
	}
	fmt.Fprintln(stdout, accessLabel)
	if err := runAccess(script, stdout, stderr); err != nil {
		return nil, fmt.Errorf("error: cannot run %s: %v", script, err)
	}
	return installer.Apply(e.Cfg, e.Exec, s, installed, commit)
}

// realExec runs a command on this machine and returns its combined output. dir "" is the current folder.
func realExec(dir, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	return string(out), err
}
