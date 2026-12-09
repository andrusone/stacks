package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// The read-access stubs (T1): a stub git on PATH that reads a repository only once the state file exists, and
// a stub git-access.sh at GIT_ACCESS_SH that logs its arguments and, when makeReadable is set, creates the
// state file (what a real sign-in does). Nothing outside the test's temp folder is touched.
type accessRig struct {
	state, log string
}

func writeExec(t *testing.T, path, text string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(text), 0o755); err != nil {
		t.Fatal(err)
	}
}

func setupAccess(t *testing.T, makeReadable bool) accessRig {
	t.Helper()
	dir := t.TempDir()
	bin := filepath.Join(dir, "bin")
	if err := os.MkdirAll(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	rig := accessRig{state: filepath.Join(dir, "state"), log: filepath.Join(dir, "access.log")}
	realGit, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	writeExec(t, filepath.Join(bin, "git"), `#!/bin/sh
if [ "$1" != ls-remote ]; then exec "$STUB_REAL_GIT" "$@"; fi
if [ -e "$STUB_STATE" ]; then exit 0; fi
echo "fatal: could not read Username for 'https://github.com': terminal prompts disabled" >&2
exit 128
`)
	script := filepath.Join(dir, "git-access.sh")
	body := "#!/bin/sh\necho \"$@\" >> \"$STUB_LOG\"\n"
	if makeReadable {
		body += "touch \"$STUB_STATE\"\n"
	}
	writeExec(t, script, body)
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("STUB_STATE", rig.state)
	t.Setenv("STUB_REAL_GIT", realGit)
	t.Setenv("STUB_LOG", rig.log)
	t.Setenv("GIT_ACCESS_SH", script)
	return rig
}

// readLog is what the stub git-access.sh logged: "" when it never ran.
func (r accessRig) readLog(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile(r.log)
	if os.IsNotExist(err) {
		return ""
	}
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// setTerminal fakes whether stdin and stdout are a terminal for the rest of the test.
func setTerminal(t *testing.T, on bool) {
	t.Helper()
	prev := accessTerminal
	accessTerminal = func() bool { return on }
	t.Cleanup(func() { accessTerminal = prev })
}

// blockedAlpha is the blocked: line the access check prints for the stack's repository and the stub git's text.
const blockedAlpha = "blocked: cannot read andrusone/alpha: fatal: could not read Username for 'https://github.com': terminal prompts disabled; run machine's git-access.sh --role personal --skip repo,repos"

// accessApplyEnv is applyEnv with alpha declaring one repository the stub git must be able to read.
func accessApplyEnv(t *testing.T) (env, *fakeCommands, string) {
	t.Helper()
	e, fc, stacks := applyEnv(t)
	path := filepath.Join(stacks, "alpha", "stack.toml")
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	writeFile(t, path, string(b)+"repos = [\"andrusone/alpha\"]\n")
	return e, fc, stacks
}

// No terminal: the blocked line is printed, exit 1, and git-access.sh is never run (SI-FR-12, MV4-1).
func TestApplyNoTerminalRunsNothing(t *testing.T) {
	rig := setupAccess(t, true)
	setTerminal(t, false)
	e, fc, _ := accessApplyEnv(t)
	code, out, errs := runEnv(e, "--stack", "alpha", "--apply")
	if code != 1 {
		t.Errorf("exit %d, want 1", code)
	}
	if !strings.Contains(out, blockedAlpha) {
		t.Errorf("stdout has no %q:\n%s", blockedAlpha, out)
	}
	if strings.Contains(out, "access: running") || errs == "" {
		t.Errorf("stdout %q, stderr %q: want no access line and an error on stderr", out, errs)
	}
	if got := rig.readLog(t); got != "" {
		t.Errorf("git-access.sh ran without a terminal: %q", got)
	}
	for _, c := range fc.calls {
		if strings.Contains(c, "install apply") || strings.Contains(c, "sudo") {
			t.Errorf("made a change: %q", c)
		}
	}
}

// Terminal, blocked, and the script makes git read the repository: it runs once with exactly --role personal --skip repo,repos,
// the check runs again and passes, and the apply carries on to applied (exit 0).
func TestApplyTerminalStubPassesEndsApplied(t *testing.T) {
	rig := setupAccess(t, true)
	setTerminal(t, true)
	e, fc, _ := accessApplyEnv(t)
	code, out, errs := runEnv(e, "--stack", "alpha", "--apply")
	if code != 0 || errs != "" {
		t.Fatalf("exit %d, stderr %q; want 0 and nothing on stderr\n%s", code, errs, out)
	}
	if want := "access: running git-access.sh --role personal --skip repo,repos"; !strings.Contains(out, want) {
		t.Errorf("stdout has no %q:\n%s", want, out)
	}
	if strings.Contains(out, "blocked:") {
		t.Errorf("stdout has a blocked: line after the script made access work:\n%s", out)
	}
	if got := rig.readLog(t); got != "--role personal --skip repo,repos\n" {
		t.Errorf("git-access.sh got %q, want exactly --role personal --skip repo,repos once", got)
	}
	if !strings.Contains(strings.Join(fc.calls, "\n"), "install apply") {
		t.Errorf("the apply did not carry on: %v", fc.calls)
	}
	if last := lastLineOf(out); last != "changes: 6" {
		t.Errorf("last line %q, want changes: 6\n%s", last, out)
	}
}

// Terminal, blocked, and the script does not make git read it: the same blocked: line, exit 1, and no change.
func TestApplyTerminalStubStillBlockedStopsBeforeAnyChange(t *testing.T) {
	rig := setupAccess(t, false)
	setTerminal(t, true)
	e, fc, _ := accessApplyEnv(t)
	code, out, _ := runEnv(e, "--stack", "alpha", "--apply")
	if code != 1 {
		t.Errorf("exit %d, want 1", code)
	}
	if !strings.Contains(out, blockedAlpha) {
		t.Errorf("stdout has no %q:\n%s", blockedAlpha, out)
	}
	if got := rig.readLog(t); got != "--role personal --skip repo,repos\n" {
		t.Errorf("git-access.sh got %q, want exactly one run with --role personal --skip repo,repos", got)
	}
	for _, c := range fc.calls {
		if strings.Contains(c, "install apply") || strings.Contains(c, "sudo") || strings.Contains(c, "install -m 644") {
			t.Errorf("made a change after a failed access check: %q", c)
		}
	}
}

// Terminal, blocked, but git-access.sh is in neither place: the not-found line, exit 1, and nothing runs.
func TestApplyTerminalNoScriptStops(t *testing.T) {
	rig := setupAccess(t, true)
	setTerminal(t, true)
	missing := filepath.Join(t.TempDir(), "nope.sh")
	t.Setenv("GIT_ACCESS_SH", missing)
	e, fc, _ := accessApplyEnv(t)
	code, out, errs := runEnv(e, "--stack", "alpha", "--apply")
	if code != 1 || !strings.Contains(out, accessNotFound) || errs == "" {
		t.Errorf("exit %d, stdout %q, stderr %q; want 1, the not-found line, and an error", code, out, errs)
	}
	if strings.Contains(out, accessLabel) || rig.readLog(t) != "" {
		t.Errorf("ran a script that is not there: stdout %q", out)
	}
	for _, c := range fc.calls {
		if strings.Contains(c, "install apply") {
			t.Errorf("the apply ran: %q", c)
		}
	}
}

// A dry run never runs git-access.sh, even at a terminal (SI-FR-12).
func TestDryRunNeverRunsGitAccess(t *testing.T) {
	rig := setupAccess(t, true)
	setTerminal(t, true)
	e, _, _ := accessApplyEnv(t)
	code, out, _ := runEnv(e, "--stack", "alpha")
	if code != 1 || !strings.Contains(out, blockedAlpha) {
		t.Errorf("exit %d, stdout %q; want 1 and the blocked line", code, out)
	}
	if got := rig.readLog(t); got != "" {
		t.Errorf("a dry run ran git-access.sh: %q", got)
	}
}

// Without GIT_ACCESS_SH, machine's copy beside the stacks clone is used (../machine/tools/git-access/git-access.sh).
func TestAccessScriptBesideClone(t *testing.T) {
	t.Setenv("GIT_ACCESS_SH", "")
	root := t.TempDir()
	clone := filepath.Join(root, "stacks")
	if got, ok := accessScript(clone); ok {
		t.Errorf("found %q with no machine checkout", got)
	}
	beside := filepath.Join(root, "machine", "tools", "git-access", "git-access.sh")
	if err := os.MkdirAll(filepath.Dir(beside), 0o755); err != nil {
		t.Fatal(err)
	}
	writeExec(t, beside, "#!/bin/sh\n")
	if got, ok := accessScript(clone); !ok || got != beside {
		t.Errorf("accessScript = %q, %v; want %q, true", got, ok, beside)
	}
}

func lastLineOf(s string) string {
	lines := strings.Split(strings.TrimRight(s, "\n"), "\n")
	return lines[len(lines)-1]
}

// A printed "run: bash <path> <args>" hint is run exactly as printed: no --skip is added (ST568, ST544).
func TestApplyHintRunsExactlyPrintedArgsNoSkip(t *testing.T) {
	setTerminal(t, true)
	e, _, stacks := applyEnv(t)
	dir := t.TempDir()
	key, log := filepath.Join(dir, "zone-deploy-key"), filepath.Join(dir, "log")
	script := filepath.Join(dir, "git-access.sh")
	writeHintStub(t, script, key, log)
	writeHintStep(t, stacks, key, script+" "+deployArgs)
	runEnv(e, "--stack", "alpha", "--apply")
	got := readIfExists(t, log)
	if got != deployArgs+"\n" || strings.Contains(got, "--skip") {
		t.Errorf("git-access.sh got %q, want exactly %q with no --skip", got, deployArgs)
	}
}
