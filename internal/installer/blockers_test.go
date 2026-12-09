package installer

import (
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"stacks/internal/stack"
)

// cleanInput returns a stack that needs keys A and B, with a complete env file, a clean clone and /svr mounted.
// Every path is in a temp folder, so nothing real is read.
func cleanInput(t *testing.T) BlockerInput {
	t.Helper()
	dir := t.TempDir()
	env := filepath.Join(dir, "demo.env")
	if err := os.WriteFile(env, []byte("A=1\nB=2\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	clone := filepath.Join(dir, "clone")
	if err := exec.Command("git", "init", "-q", clone).Run(); err != nil {
		t.Fatal(err)
	}
	mounts := filepath.Join(dir, "mounts")
	if err := os.WriteFile(mounts, []byte("/dev/sdb1 /svr ext4 rw 0 0\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	return BlockerInput{
		Stack:      stack.Stack{Name: "demo", Env: []string{"A", "B"}},
		EnvFile:    env,
		ExampleEnv: writeExample(t, dir, "A=\nB=\n"),
		CloneDir:   clone,
		SvrDir:     "/svr",
		MountsPath: mounts,
	}
}

func writeExample(t *testing.T, dir, content string) string {
	t.Helper()
	p := filepath.Join(dir, "example.env")
	if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func wantLines(t *testing.T, got []string, want ...string) {
	t.Helper()
	if len(got) == 0 && len(want) == 0 {
		return
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("blockers\n got: %q\nwant: %q", got, want)
	}
}

func TestBlockersCleanInputHasNoLines(t *testing.T) {
	wantLines(t, Blockers(cleanInput(t)))
}

func TestBlockersMissingEnvFileNamesKeysAndExample(t *testing.T) {
	in := cleanInput(t)
	in.EnvFile = filepath.Join(t.TempDir(), "absent.env")
	wantLines(t, Blockers(in),
		"blocked: "+in.EnvFile+" is missing; it must hold: A, B",
		"example: A=\nB=",
	)
}

// ST348: a stack that declares no env names needs no env file, and none is created.
func TestBlockersNoDeclaredEnvNeedsNoFile(t *testing.T) {
	in := cleanInput(t)
	in.Stack.Env = nil
	in.EnvFile = filepath.Join(t.TempDir(), "absent.env")
	wantLines(t, Blockers(in))
	if _, err := os.Stat(in.EnvFile); !os.IsNotExist(err) {
		t.Errorf("env file exists or cannot be checked (%v); want it not created", err)
	}
}

// ST348: a stack that declares a name still blocks when its file is missing.
func TestBlockersDeclaredEnvStillNeedsFile(t *testing.T) {
	in := cleanInput(t)
	in.Stack.Env = []string{"A"}
	in.EnvFile = filepath.Join(t.TempDir(), "absent.env")
	wantLines(t, Blockers(in),
		"blocked: "+in.EnvFile+" is missing; it must hold: A",
		"example: A=\nB=",
	)
}

func TestBlockersEnvFileMissingOneKey(t *testing.T) {
	in := cleanInput(t)
	if err := os.WriteFile(in.EnvFile, []byte("A=1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	wantLines(t, Blockers(in),
		"blocked: "+in.EnvFile+" has no value for: B",
		"example: A=\nB=",
	)
}

func TestBlockersEmptyValueCountsAsMissing(t *testing.T) {
	in := cleanInput(t)
	if err := os.WriteFile(in.EnvFile, []byte("A=1\nB=\n# B=2\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	wantLines(t, Blockers(in),
		"blocked: "+in.EnvFile+" has no value for: B",
		"example: A=\nB=",
	)
}

func TestBlockersUnreadableExampleIsSkipped(t *testing.T) {
	in := cleanInput(t)
	in.EnvFile = filepath.Join(t.TempDir(), "absent.env")
	in.ExampleEnv = filepath.Join(t.TempDir(), "no-example.env")
	wantLines(t, Blockers(in), "blocked: "+in.EnvFile+" is missing; it must hold: A, B")
}

// trackFiles writes and commits the named files in the clone, so a later change to one is a tracked change.
func trackFiles(t *testing.T, clone string, names ...string) {
	t.Helper()
	for _, n := range names {
		if err := os.WriteFile(filepath.Join(clone, n), []byte("one\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	args := append([]string{"-C", clone, "add", "--"}, names...)
	for _, c := range [][]string{args, {"-C", clone, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "seed"}} {
		if out, err := exec.Command("git", c...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", c, err, out)
		}
	}
}

// modify changes each named file, so each is a modified tracked file.
func modify(t *testing.T, clone string, names ...string) {
	t.Helper()
	for _, n := range names {
		if err := os.WriteFile(filepath.Join(clone, n), []byte("two\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func TestBlockersDirtyCloneSaysToCommitOrDiscard(t *testing.T) {
	in := cleanInput(t)
	trackFiles(t, in.CloneDir, "tracked.txt")
	modify(t, in.CloneDir, "tracked.txt")
	wantLines(t, Blockers(in),
		"blocked: the stacks clone "+in.CloneDir+" has uncommitted changes; commit or discard them: tracked.txt",
	)
}

// SI-FR-06: an untracked folder is a note, and it never blocks.
func TestBlockersOnlyUntrackedFolderIsANoteAndNeverBlocks(t *testing.T) {
	in := cleanInput(t)
	if err := os.MkdirAll(filepath.Join(in.CloneDir, "newdir"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(in.CloneDir, "newdir", "x.txt"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	wantLines(t, Blockers(in), "note: untracked in "+in.CloneDir+": newdir/")
	for _, l := range Blockers(in) {
		if strings.HasPrefix(l, "blocked:") {
			t.Errorf("untracked folder blocks: %q", l)
		}
	}
}

// SI-FR-06: a blocked clone lists at most 10 paths, then "and n more"; untracked notes follow the blocked line.
func TestBlockersListsAtMostTenChangedPaths(t *testing.T) {
	in := cleanInput(t)
	var names []string
	for i := 1; i <= 12; i++ {
		names = append(names, fmt.Sprintf("f%02d.txt", i))
	}
	trackFiles(t, in.CloneDir, names...)
	modify(t, in.CloneDir, names...)
	if err := os.WriteFile(filepath.Join(in.CloneDir, "loose.txt"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	got := Blockers(in)
	want := "blocked: the stacks clone " + in.CloneDir + " has uncommitted changes; commit or discard them: " +
		strings.Join(names[:10], ", ") + ", and 2 more"
	wantLines(t, got, want, "note: untracked in "+in.CloneDir+": loose.txt")
}

func TestBlockersCloneThatIsNotARepoIsReported(t *testing.T) {
	in := cleanInput(t)
	in.CloneDir = t.TempDir()
	got := Blockers(in)
	if len(got) != 1 || !strings.HasPrefix(got[0], "blocked: cannot read the stacks clone "+in.CloneDir+": ") {
		t.Errorf("blockers %q, want one line that the clone cannot be read", got)
	}
}

func TestBlockersSvrNotMounted(t *testing.T) {
	in := cleanInput(t)
	if err := os.WriteFile(in.MountsPath, []byte("/dev/sdb1 /home ext4 rw 0 0\n/dev/sdb2 /svrx ext4 rw 0 0\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	wantLines(t, Blockers(in),
		"blocked: /svr is not a mounted filesystem; mount it first (this script never mounts or formats anything)",
	)
}

func TestBlockersSvrMountsFileMissingCountsAsNotMounted(t *testing.T) {
	in := cleanInput(t)
	in.MountsPath = filepath.Join(t.TempDir(), "absent")
	wantLines(t, Blockers(in),
		"blocked: /svr is not a mounted filesystem; mount it first (this script never mounts or formats anything)",
	)
}

func TestBlockersReportsAllInOrder(t *testing.T) {
	in := cleanInput(t)
	in.EnvFile = filepath.Join(t.TempDir(), "absent.env")
	trackFiles(t, in.CloneDir, "tracked.txt")
	modify(t, in.CloneDir, "tracked.txt")
	if err := os.WriteFile(in.MountsPath, []byte("/dev/sdb1 /home ext4 rw 0 0\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	got := Blockers(in)
	if len(got) != 4 {
		t.Fatalf("got %d lines %q, want 4 (the env line, its example, the clone, the mount)", len(got), got)
	}
	if !strings.HasPrefix(got[0], "blocked: "+in.EnvFile+" is missing") || got[1] != "example: A=\nB=" ||
		!strings.Contains(got[2], "has uncommitted changes") || !strings.Contains(got[3], "/svr is not a mounted") {
		t.Errorf("order wrong: %q", got)
	}
}

func TestBlockersChangesNothingOnDisk(t *testing.T) {
	in := cleanInput(t)
	in.EnvFile = filepath.Join(t.TempDir(), "absent.env")
	if err := os.WriteFile(filepath.Join(in.CloneDir, "new.txt"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	before := snapshot(t, filepath.Dir(in.EnvFile), in.CloneDir, filepath.Dir(in.MountsPath))
	Blockers(in)
	if after := snapshot(t, filepath.Dir(in.EnvFile), in.CloneDir, filepath.Dir(in.MountsPath)); !reflect.DeepEqual(before, after) {
		t.Errorf("files changed:\nbefore %q\nafter  %q", before, after)
	}
}

// snapshot lists every path under the given folders with its size, to show nothing was written.
func snapshot(t *testing.T, roots ...string) []string {
	t.Helper()
	var out []string
	for _, root := range roots {
		_ = filepath.Walk(root, func(p string, info os.FileInfo, err error) error {
			if err != nil {
				return nil
			}
			out = append(out, p+" "+map[bool]string{true: "dir", false: "file"}[info.IsDir()])
			return nil
		})
	}
	return out
}

// SI-FR-13: a key in env_found is not missing when the file exists (absent or empty); other keys still are, and
// with no file every key of env is named, as before.
func TestBlockersEnvFound(t *testing.T) {
	in := cleanInput(t)
	in.Stack.EnvFound = []string{"B"}
	ex := "example: A=\nB="
	for file, want := range map[string]string{"A=1\n": "", "A=1\nB=\n": "", "B=\n": "A"} {
		if err := os.WriteFile(in.EnvFile, []byte(file), 0o600); err != nil {
			t.Fatal(err)
		}
		if want == "" {
			wantLines(t, Blockers(in))
		} else {
			wantLines(t, Blockers(in), "blocked: "+in.EnvFile+" has no value for: "+want, ex)
		}
	}
	in.EnvFile = filepath.Join(t.TempDir(), "absent.env")
	wantLines(t, Blockers(in), "blocked: "+in.EnvFile+" is missing; it must hold: A, B", ex)
}

// ST576: an env file that exists but cannot be read says so and gives the chown that fixes it, not "is missing".
func TestBlockersEnvFileUnreadableSaysToChown(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root reads a mode 000 file, so the permission error cannot happen")
	}
	in := cleanInput(t)
	if err := os.Chmod(in.EnvFile, 0o000); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(in.EnvFile, 0o600) })
	u, err := user.Current()
	if err != nil {
		t.Fatal(err)
	}
	wantLines(t, Blockers(in),
		fmt.Sprintf("blocked: %s exists but %s cannot read it; run: sudo chown %s %s", in.EnvFile, u.Username, u.Username, in.EnvFile),
		"example: A=\nB=",
	)
}

// ST576: a failed install plan step is followed by its own last stderr line as cause:.
func TestPlanStepFailureGivesCause(t *testing.T) {
	dir := t.TempDir()
	script := "#!/bin/sh\nprintf 'error: x\\n' >&2\nexit 1\n"
	if err := os.WriteFile(filepath.Join(dir, "install"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	got, _ := planStep(stack.Stack{Name: "demo", Dir: dir})
	wantLines(t, got, "blocked: install plan failed: error: x", "cause: error: x")
}

func TestPlanStepFailureCauseIsLastStderrLine(t *testing.T) {
	dir := t.TempDir()
	script := "#!/bin/sh\nprintf 'starting\\nerror: x\\n\\n' >&2\nexit 3\n"
	if err := os.WriteFile(filepath.Join(dir, "install"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	got, _ := planStep(stack.Stack{Name: "demo", Dir: dir})
	wantLines(t, got, "blocked: install plan failed: starting", "cause: error: x")
}

// ST576: a failed step with no stderr still gets a cause: line, from the error itself.
func TestPlanStepFailureWithNoStderrGivesCause(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "install"), []byte("#!/bin/sh\nexit 1\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	got, _ := planStep(stack.Stack{Name: "demo", Dir: dir})
	if len(got) != 2 || got[0] != "blocked: install plan failed: exit status 1" || got[1] != "cause: exit status 1" {
		t.Errorf("got %q, want the failed line then a cause line with the exit status", got)
	}
}
