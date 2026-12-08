package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeCommands records every command through env.Exec and runs none. git rev-parse answers with a commit;
// "install apply" answers with the given output and error; everything else is quiet and succeeds.
type fakeCommands struct {
	calls   []string
	applyOK bool
	applyTx string
}

func (f *fakeCommands) exec(dir, name string, args ...string) (string, error) {
	call := strings.TrimSpace(name + " " + strings.Join(args, " "))
	f.calls = append(f.calls, call)
	switch {
	case name == "git":
		return "abc1234\n", nil
	case strings.HasSuffix(call, "install apply"):
		if !f.applyOK {
			return f.applyTx, fmt.Errorf("exit status 1")
		}
		return f.applyTx, nil
	}
	return "", nil
}

// applyEnv is a test env for --apply: a stack alpha with a plan that has one step change, and the fake
// commands. The records and folders do not exist yet, so the first apply makes them all.
func applyEnv(t *testing.T) (env, *fakeCommands, string) {
	t.Helper()
	stacks := t.TempDir()
	writeStack(t, stacks, "alpha", "first one")
	writeInstall(t, stacks, "alpha", "would: install alpha step", "changes: 1")
	e, _ := testEnv(t, stacks)
	// Every stack needs its env file, even an empty one when it has no values (as the dry run tests do).
	writeFile(t, filepath.Join(e.Cfg.EnvDir, "alpha.env"), "")
	fc := &fakeCommands{applyOK: true, applyTx: "alpha step ran\nchanges: 1\n"}
	e.Exec = fc.exec
	return e, fc, stacks
}

// --apply through runWith prints each line, the step's output included, ends with changes: n and exits 0.
func TestApplyThroughRunWithPrintsLinesAndExitsZero(t *testing.T) {
	e, fc, _ := applyEnv(t)
	code, out, errs := runEnv(e, "--stack", "alpha", "--apply")
	if code != 0 || errs != "" {
		t.Fatalf("exit %d, stderr %q; want 0 and nothing on stderr\n%s", code, errs, out)
	}
	lines := strings.Split(strings.TrimRight(out, "\n"), "\n")
	if last := lines[len(lines)-1]; last != "changes: 6" {
		t.Errorf("last line %q, want changes: 6 (four folders, the step's 1, the record)\n%s", last, out)
	}
	for _, want := range []string{"alpha step ran", "done: record " + filepath.Join(e.Cfg.RecordsDir, "alpha")} {
		if !strings.Contains(out, want) {
			t.Errorf("stdout has no %q:\n%s", want, out)
		}
	}
	if !strings.Contains(strings.Join(fc.calls, "\n"), "git -C "+e.Cfg.CloneDir+" rev-parse HEAD") {
		t.Errorf("the commit was not read from the clone: %v", fc.calls)
	}
}

// A failing install step exits 1, prints its last line on stderr, and never installs the record.
func TestApplyFailingStepExitsOneWithItsLastLine(t *testing.T) {
	e, fc, _ := applyEnv(t)
	fc.applyOK = false
	fc.applyTx = "half\nboom at the step\n"
	code, _, errs := runEnv(e, "--stack", "alpha", "--apply")
	if code != 1 || !strings.Contains(errs, "boom at the step") {
		t.Errorf("exit %d, stderr %q; want 1 and the step's last line", code, errs)
	}
	for _, c := range fc.calls {
		if strings.Contains(c, "install -m 644") {
			t.Errorf("the record was installed after a failure: %q", c)
		}
	}
}

// Root stops at the preflight with the root line and runs no command.
func TestApplyRootStopsWithOneLine(t *testing.T) {
	e, fc, _ := applyEnv(t)
	e.Pre.UID = 0
	code, out, errs := runEnv(e, "--stack", "alpha", "--apply")
	if code != 1 || out != "" || !strings.Contains(errs, "not root") {
		t.Errorf("exit %d, stdout %q, stderr %q; want 1, empty stdout, the root line", code, out, errs)
	}
	if len(fc.calls) != 0 {
		t.Errorf("ran %v, want nothing", fc.calls)
	}
}

// The printed hint of the zone deploy key (ST542, 45-zone-timer): "run: bash <path> <args>". deployArgs are its args.
const deployArgs = "--role prod --deploy-repo andrusone/zone"

// writeHintStub is a git-access.sh stand-in: it logs its arguments and, like a real sign-in, creates the key.
func writeHintStub(t *testing.T, path, key, log string) {
	t.Helper()
	writeExec(t, path, "#!/bin/sh\necho \"$@\" >> '"+log+"'\ntouch '"+key+"'\n")
}

// writeHintStep makes alpha's install plan print the blocked: line the zone timer prints while the key is missing,
// naming hint as the command to run, and a plan with one change once the key exists. Blocked, it exits 1 as the step does.
func writeHintStep(t *testing.T, stacks, key, hint string) {
	t.Helper()
	text := "#!/bin/sh\n" +
		"if [ \"$1\" = plan ]; then\n" +
		"  if [ -e '" + key + "' ]; then echo 'would: install alpha step'; echo 'changes: 1'; exit 0; fi\n" +
		"  echo 'blocked: no deploy key at " + key + "; run: bash " + hint + "'\n" +
		"  exit 1\n" +
		"fi\n" +
		"echo 'alpha step ran'\necho 'changes: 1'\n"
	writeExec(t, filepath.Join(stacks, "alpha", "install"), text)
}

// readIfExists is what a stub logged: "" when it never ran.
func readIfExists(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return ""
	}
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// Terminal, blocked by a printed "run: bash <path> <args>": the named git-access.sh runs once with exactly those
// args, the plan runs again and passes, and the apply carries on to changes: 6 with exit 0 (ST544, SI-FR-12).
func TestApplyHintRunsPrintedCommandOnceAtTerminal(t *testing.T) {
	setTerminal(t, true)
	e, fc, stacks := applyEnv(t)
	dir := t.TempDir()
	key, log := filepath.Join(dir, "zone-deploy-key"), filepath.Join(dir, "log")
	script := filepath.Join(dir, "git-access.sh")
	writeHintStub(t, script, key, log)
	writeHintStep(t, stacks, key, script+" "+deployArgs)
	code, out, errs := runEnv(e, "--stack", "alpha", "--apply")
	if code != 0 || errs != "" {
		t.Fatalf("exit %d, stderr %q; want 0 and nothing on stderr\n%s", code, errs, out)
	}
	if want := "access: running bash " + script + " " + deployArgs; !strings.Contains(out, want) {
		t.Errorf("stdout has no %q:\n%s", want, out)
	}
	if strings.Contains(out, "blocked:") {
		t.Errorf("stdout has a blocked: line after the script made the key:\n%s", out)
	}
	if got := readIfExists(t, log); got != deployArgs+"\n" {
		t.Errorf("git-access.sh got %q, want exactly %q once", got, deployArgs)
	}
	if !strings.Contains(strings.Join(fc.calls, "\n"), "install apply") {
		t.Errorf("the apply did not carry on: %v", fc.calls)
	}
	if last := lastLineOf(out); last != "changes: 6" {
		t.Errorf("last line %q, want changes: 6\n%s", last, out)
	}
}

// No terminal: the printed hint is shown, exit 1, and nothing runs (SI-FR-12, MV4-1).
func TestApplyHintNoTerminalRunsNothing(t *testing.T) {
	setTerminal(t, false)
	e, fc, stacks := applyEnv(t)
	dir := t.TempDir()
	key, log := filepath.Join(dir, "zone-deploy-key"), filepath.Join(dir, "log")
	script := filepath.Join(dir, "git-access.sh")
	writeHintStub(t, script, key, log)
	writeHintStep(t, stacks, key, script+" "+deployArgs)
	code, out, errs := runEnv(e, "--stack", "alpha", "--apply")
	if code != 1 || errs == "" || !strings.Contains(out, "run: bash "+script) {
		t.Errorf("exit %d, stdout %q, stderr %q; want 1, the printed hint, and an error", code, out, errs)
	}
	if got := readIfExists(t, log); got != "" {
		t.Errorf("git-access.sh ran without a terminal: %q", got)
	}
	for _, c := range fc.calls {
		if strings.Contains(c, "install apply") {
			t.Errorf("the apply ran: %q", c)
		}
	}
}

// A hint naming any script other than git-access.sh is never run, even at a terminal (ST544, fails first with
// the name check removed from printedRun).
func TestApplyHintOtherScriptIsNeverRun(t *testing.T) {
	setTerminal(t, true)
	e, fc, stacks := applyEnv(t)
	dir := t.TempDir()
	key, log := filepath.Join(dir, "zone-deploy-key"), filepath.Join(dir, "log")
	other := filepath.Join(dir, "other.sh")
	writeHintStub(t, other, key, log)
	writeHintStep(t, stacks, key, other+" "+deployArgs)
	code, out, _ := runEnv(e, "--stack", "alpha", "--apply")
	if code != 1 || !strings.Contains(out, "run: bash "+other) {
		t.Errorf("exit %d, stdout %q; want 1 and the printed hint", code, out)
	}
	if got := readIfExists(t, log); got != "" {
		t.Errorf("a script that is not git-access.sh ran: %q", got)
	}
	if strings.Contains(out, "access: running") {
		t.Errorf("announced a run for a script that is not git-access.sh:\n%s", out)
	}
	for _, c := range fc.calls {
		if strings.Contains(c, "install apply") {
			t.Errorf("the apply ran: %q", c)
		}
	}
}

// Terminal, blocked by a hint, and the printed command does not make the key: the same blocked: line after one
// run, exit 1, and no apply (one run, one retest).
func TestApplyHintStillBlockedStopsAfterOneRun(t *testing.T) {
	setTerminal(t, true)
	e, fc, stacks := applyEnv(t)
	dir := t.TempDir()
	key, log := filepath.Join(dir, "zone-deploy-key"), filepath.Join(dir, "log")
	script := filepath.Join(dir, "git-access.sh")
	writeExec(t, script, "#!/bin/sh\necho \"$@\" >> '"+log+"'\n")
	writeHintStep(t, stacks, key, script+" "+deployArgs)
	code, out, _ := runEnv(e, "--stack", "alpha", "--apply")
	if code != 1 || !strings.Contains(out, "blocked: no deploy key at "+key) {
		t.Errorf("exit %d, stdout %q; want 1 and the same blocked: line", code, out)
	}
	if got := readIfExists(t, log); got != deployArgs+"\n" {
		t.Errorf("git-access.sh got %q, want exactly one run", got)
	}
	for _, c := range fc.calls {
		if strings.Contains(c, "install apply") {
			t.Errorf("the apply ran after access still failed: %q", c)
		}
	}
}

// printedRun takes only a git-access.sh path and the args as printed; other scripts and lines without the hint are refused.
func TestPrintedRun(t *testing.T) {
	cases := []struct {
		line string
		path string
		args []string
		ok   bool
	}{
		{"blocked: no deploy key at /k; run: bash /m/tools/git-access/git-access.sh --role prod --deploy-repo andrusone/zone",
			"/m/tools/git-access/git-access.sh", []string{"--role", "prod", "--deploy-repo", "andrusone/zone"}, true},
		{"blocked: no deploy key at /k; run: bash git-access.sh", "git-access.sh", nil, true},
		{"blocked: no deploy key at /k; run: bash /m/evil.sh --role prod", "", nil, false},
		{"blocked: no deploy key at /k; run: bash /m/git-access.sh.evil --role prod", "", nil, false},
		{"blocked: no deploy key at /k; run: sh /m/git-access.sh --role prod", "", nil, false},
		{"would: run: bash /m/git-access.sh", "", nil, false},
	}
	for _, c := range cases {
		path, args, ok := printedRun(c.line)
		if ok != c.ok || path != c.path || strings.Join(args, " ") != strings.Join(c.args, " ") {
			t.Errorf("printedRun(%q) = %q, %q, %v; want %q, %q, %v", c.line, path, args, ok, c.path, c.args, c.ok)
		}
	}
}
