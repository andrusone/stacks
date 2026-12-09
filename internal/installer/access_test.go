package installer

import (
	"os"
	"os/exec"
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

const denied = "blocked: cannot read acme/tools: fatal: repository 'https://github.com/acme/tools/' not found; run machine's git-access.sh --role personal --skip repo,repos"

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
		"blocked: cannot read acme/bad: fatal: no such repo; run machine's git-access.sh --role personal --skip repo,repos",
		"blocked: cannot read acme/bad2: fatal: no such repo; run machine's git-access.sh --role personal --skip repo,repos",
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
	want := "blocked: cannot read acme/tools: fatal: denied; run machine's git-access.sh --role personal --skip repo,repos"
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

// envRepo is cleanInput for a stack whose env file also holds REPO=value, with git stub.
func envRepo(t *testing.T, git, value string) BlockerInput {
	t.Helper()
	in := cleanInput(t)
	if err := os.WriteFile(in.EnvFile, []byte("A=1\nB=2\nREPO="+value+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	in.Stack.Repos = []string{"env:REPO"}
	in.Git = git
	return in
}

// SI-FR-12: an env:KEY whose address is a local bare repository passes, with real git.
func TestAccessEnvKeyLocalBareRepoPasses(t *testing.T) {
	bare := filepath.Join(t.TempDir(), "zone.git")
	if out, err := exec.Command("git", "init", "-q", "--bare", bare).CombinedOutput(); err != nil {
		t.Fatalf("git init --bare: %v: %s", err, out)
	}
	wantLines(t, Blockers(envRepo(t, "", bare)))
}

// SI-FR-12: an env:KEY whose address does not exist gives one blocked: cannot read <address> line.
func TestAccessEnvKeyMissingPathGivesOneLine(t *testing.T) {
	addr := filepath.Join(t.TempDir(), "absent.git")
	got := Blockers(envRepo(t, "", addr))
	if len(got) != 1 || !strings.HasPrefix(got[0], "blocked: cannot read "+addr+": ") {
		t.Errorf("blockers %q, want one line naming %s", got, addr)
	}
}

// SI-FR-12: the address is tested as given, with git never prompting; git is not run when the value is absent.
func TestAccessEnvKeyAddressAsGiven(t *testing.T) {
	log := filepath.Join(t.TempDir(), "args")
	git := stubGit(t, "echo \"$* prompt=$GIT_TERMINAL_PROMPT\" >> "+log+"\nexit 0")
	wantLines(t, Blockers(envRepo(t, git, "/srv/zone.git")))
	got, err := os.ReadFile(log)
	if err != nil {
		t.Fatal(err)
	}
	if want := "ls-remote /srv/zone.git HEAD prompt=0\n"; string(got) != want {
		t.Errorf("git was called with %q, want %q", got, want)
	}
}

// SI-FR-12: an env:KEY whose value is empty or absent is skipped with no line, and git is never run.
func TestAccessEnvKeyEmptyOrAbsentIsSkipped(t *testing.T) {
	git := stubGit(t, "exit 128")
	wantLines(t, Blockers(envRepo(t, git, "")))
	in := envRepo(t, git, "")
	if err := os.WriteFile(in.EnvFile, []byte("A=1\nB=2\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	wantLines(t, Blockers(in))
}

// SI-FR-12: an env:KEY whose value equals the example.env value for KEY is a placeholder: no line, and git is never run.
func TestAccessEnvKeyPlaceholderSkipsCheck(t *testing.T) {
	log := filepath.Join(t.TempDir(), "args")
	git := stubGit(t, "echo \"$*\" >> "+log+"\nexit 128")
	in := envRepo(t, git, "https://192.0.2.10/andrusone/zone.git")
	in.ExampleEnv = writeExample(t, filepath.Dir(in.EnvFile), "REPO=https://192.0.2.10/andrusone/zone.git\n")
	wantLines(t, Blockers(in))
	if _, err := os.Stat(log); err == nil {
		t.Errorf("git was run for a placeholder; args logged to %s", log)
	}
}

// SI-FR-12: an unreadable env:KEY address that is not on github.com gives the check line, not the git-access.sh hint.
func TestAccessEnvKeyNonGitHubUnreadableGivesCheckHint(t *testing.T) {
	git := stubGit(t, "echo 'fatal: no such path' >&2\nexit 128")
	wantLines(t, Blockers(envRepo(t, git, "/srv/zone.git")),
		"blocked: cannot read /srv/zone.git: fatal: no such path; check the address and that this machine can reach it")
}

// SI-FR-12: an unreadable env:KEY address on github.com keeps the git-access.sh hint.
func TestAccessEnvKeyGitHubUnreadableKeepsHint(t *testing.T) {
	git := stubGit(t, "echo 'fatal: denied' >&2\nexit 128")
	wantLines(t, Blockers(envRepo(t, git, "https://github.com/o/r.git")),
		"blocked: cannot read https://github.com/o/r.git: fatal: denied; run machine's git-access.sh --role personal --skip repo,repos")
}
