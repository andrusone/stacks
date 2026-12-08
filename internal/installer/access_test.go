package installer

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"stacks/internal/stack"
)

// stubGit writes an executable git in a temp folder whose shell body is body.
func stubGit(t *testing.T, body string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), "git")
	if err := os.WriteFile(p, []byte("#!/bin/sh\n"+body+"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	return p
}

// withRepos is cleanInput for a stack that declares the given repositories and uses git stub.
func withRepos(t *testing.T, git string, repos ...string) BlockerInput {
	t.Helper()
	in := cleanInput(t)
	in.Stack.Repos = repos
	in.Git = git
	return in
}

const denied = "blocked: cannot read acme/tools: fatal: repository 'https://github.com/acme/tools/' not found; run machine's git-access.sh --role personal"

// SI-FR-12: a git that cannot read the repo gives one blocked line with git's own last error line.
func TestAccessUnreadableRepoGivesOneBlockedLine(t *testing.T) {
	git := stubGit(t, "echo 'warning: something first' >&2\necho \"fatal: repository 'https://github.com/acme/tools/' not found\" >&2\nexit 128")
	wantLines(t, Blockers(withRepos(t, git, "acme/tools")), denied)
}

// SI-FR-12: a git that can read the repo gives no line, and the test asks git with no prompt, as ls-remote HEAD.
func TestAccessReadableRepoGivesNoLine(t *testing.T) {
	log := filepath.Join(t.TempDir(), "args")
	git := stubGit(t, "echo \"$* prompt=$GIT_TERMINAL_PROMPT\" >> "+log+"\nexit 0")
	in := withRepos(t, git, "acme/tools")
	wantLines(t, Blockers(in))
	got, err := os.ReadFile(log)
	if err != nil {
		t.Fatal(err)
	}
	if want := "ls-remote https://github.com/acme/tools HEAD prompt=0\n"; string(got) != want {
		t.Errorf("git was called with %q, want %q", got, want)
	}
}

// SI-FR-12: a stack with no repos never runs git, and the git path is not needed.
func TestAccessNoReposNeverRunsGit(t *testing.T) {
	in := withRepos(t, filepath.Join(t.TempDir(), "absent-git"))
	in.Stack.Repos = nil
	wantLines(t, Blockers(in))
}

// SI-FR-12: each declared repo is tested in order; only the unreadable ones give a line.
func TestAccessOnlyUnreadableReposAreNamedInOrder(t *testing.T) {
	git := stubGit(t, "case \"$2\" in *bad*) echo 'fatal: no such repo' >&2; exit 128;; esac\nexit 0")
	in := withRepos(t, git, "acme/ok", "acme/bad", "acme/fine", "acme/bad2")
	wantLines(t, Blockers(in),
		"blocked: cannot read acme/bad: fatal: no such repo; run machine's git-access.sh --role personal",
		"blocked: cannot read acme/bad2: fatal: no such repo; run machine's git-access.sh --role personal",
	)
}

// SI-FR-12: a git that hangs is stopped after the timeout and reported as blocked.
func TestAccessHungGitTimesOut(t *testing.T) {
	old := accessTimeout
	accessTimeout = 100 * time.Millisecond
	defer func() { accessTimeout = old }()
	git := stubGit(t, "exec sleep 30")
	got := Blockers(withRepos(t, git, "acme/tools"))
	if len(got) != 1 || !strings.HasPrefix(got[0], "blocked: cannot read acme/tools: timed out after 100ms;") {
		t.Errorf("blockers %q, want one timeout line", got)
	}
}

// SI-FR-12: Plan passes the stack's repos to the check, and the git on the PATH is used when no git path is set.
func TestAccessPlanPassesRepos(t *testing.T) {
	git := stubGit(t, "echo 'fatal: denied' >&2\nexit 128")
	t.Setenv("PATH", filepath.Dir(git)+string(os.PathListSeparator)+os.Getenv("PATH"))
	s := stack.Stack{Name: "demo", Dir: t.TempDir(), Repos: []string{"acme/tools"}}
	cfg := Config{SvrDir: "/svr", EnvDir: t.TempDir(), CloneDir: t.TempDir(), MountsPath: writeMounts(t),
		UserExists: func(string) bool { return true }}
	got := Plan(cfg, s, nil)
	want := "blocked: cannot read acme/tools: fatal: denied; run machine's git-access.sh --role personal"
	if !got.Blocked || !hasLinePrefix(got.Lines, want) {
		t.Errorf("blocked %v, lines %q; want %q among them", got.Blocked, got.Lines, want)
	}
}

// writeMounts returns a mounts file with /svr mounted.
func writeMounts(t *testing.T) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), "mounts")
	if err := os.WriteFile(p, []byte("/dev/sdb1 /svr ext4 rw 0 0\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}
