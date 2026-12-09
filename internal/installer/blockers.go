package installer

import (
	"bufio"
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"slices"
	"strings"

	"stacks/internal/stack"
)

// BlockerInput is what Blockers checks (SI-FR-06). Paths are passed in so tests can use temp folders.
type BlockerInput struct {
	Stack      stack.Stack
	EnvFile    string // the stack's values, normally /etc/stacks/<name>.env
	ExampleEnv string // a path to the stack's example.env; skipped if unreadable
	CloneDir   string // the stacks clone
	SvrDir     string // the folder that must be a separate mount, normally /svr
	MountsPath string // a file in /proc/self/mounts format
	Git        string // the git command for the read-access check (SI-FR-12); "" means git on the PATH
}

// Blockers returns one "blocked: ..." line per problem, in order: the env values, the clone, the mount,
// then read access to each declared repository.
// It changes nothing on disk.
func Blockers(in BlockerInput) []string {
	var out []string
	out = append(out, envBlockers(in)...)
	out = append(out, cloneLines(in.CloneDir)...)
	if line := mountBlocker(in.SvrDir, in.MountsPath); line != "" {
		out = append(out, line)
	}
	return append(out, accessLines(in)...)
}

// envBlockers names the missing keys of Stack.Env in EnvFile, then the example file's content.
// A file that cannot be read counts as missing, so every key is named.
func envBlockers(in BlockerInput) []string {
	if len(in.Stack.Env) == 0 {
		return nil // env = [] (ST348): no values needed, so no file is required
	}
	data, err := os.ReadFile(in.EnvFile)
	have := map[string]string{}
	if err == nil {
		have = envValues(data)
	}
	var missing []string
	for _, k := range in.Stack.Env {
		if _, ok := have[k]; ok {
			continue
		}
		if err == nil && slices.Contains(in.Stack.EnvFound, k) {
			continue // SI-FR-13: the stack's first step fills this key in, so it is not missing
		}
		missing = append(missing, k)
	}
	if err == nil && len(missing) == 0 {
		return nil
	}
	line := fmt.Sprintf("blocked: %s has no value for: %s", in.EnvFile, strings.Join(missing, ", "))
	if err != nil {
		line = fmt.Sprintf("blocked: %s is missing", in.EnvFile)
		if len(missing) > 0 {
			line += "; it must hold: " + strings.Join(missing, ", ")
		}
		if os.IsPermission(err) { // ST576: the file is there, the running user may not read it
			u := runningUser()
			line = fmt.Sprintf("blocked: %s exists but %s cannot read it; run: sudo chown %s %s", in.EnvFile, u, u, in.EnvFile)
		}
	}
	out := []string{line}
	if ex, err := os.ReadFile(in.ExampleEnv); err == nil {
		out = append(out, "example: "+strings.TrimRight(string(ex), "\r\n"))
	}
	return out
}

// runningUser is the name the installer runs as, the one that must read the env file.
func runningUser() string {
	if u, err := user.Current(); err == nil {
		return u.Username
	}
	return "the installer user"
}

// envValues reads KEY=value lines and returns each key whose value is not empty, with that value (trimmed). A
// key given twice keeps its first non-empty value.
func envValues(data []byte) map[string]string {
	have := map[string]string{}
	sc := bufio.NewScanner(bytes.NewReader(data))
	for sc.Scan() {
		key, val, ok := strings.Cut(sc.Text(), "=")
		if !ok {
			continue
		}
		key, val = strings.TrimSpace(key), strings.TrimSpace(val)
		if _, seen := have[key]; !seen && key != "" && val != "" {
			have[key] = val
		}
	}
	return have
}

// maxListed is how many changed paths a blocked: line names before "and n more" (SI-FR-06).
const maxListed = 10

// cloneLines reads the stacks clone's status. Tracked changes (modified, deleted or staged) block: one blocked:
// line names up to maxListed of them. An untracked path never blocks; it gets one note: line. Clean gives nothing.
func cloneLines(dir string) []string {
	out, err := exec.Command("git", "-C", dir, "status", "--porcelain").Output()
	if err != nil {
		return []string{fmt.Sprintf("blocked: cannot read the stacks clone %s: %v", dir, err)}
	}
	var tracked, notes []string
	for _, l := range strings.Split(string(bytes.TrimRight(out, "\n")), "\n") {
		switch {
		case len(l) < 4:
			continue // blank line; porcelain is "XY path"
		case strings.HasPrefix(l, "?? "):
			notes = append(notes, fmt.Sprintf("note: untracked in %s: %s", dir, l[3:]))
		default:
			tracked = append(tracked, l[3:])
		}
	}
	if len(tracked) == 0 {
		return notes
	}
	listed := tracked
	more := ""
	if len(listed) > maxListed {
		more = fmt.Sprintf(", and %d more", len(listed)-maxListed)
		listed = listed[:maxListed]
	}
	blocked := fmt.Sprintf("blocked: the stacks clone %s has uncommitted changes; commit or discard them: %s%s",
		dir, strings.Join(listed, ", "), more)
	return append([]string{blocked}, notes...)
}

// mountBlocker reports a dir that is not the second field of a line in the mounts file; "" when it is mounted.
// A mounts file that cannot be read counts as not mounted.
func mountBlocker(dir, mountsPath string) string {
	want := filepath.Clean(dir)
	if f, err := os.Open(mountsPath); err == nil {
		defer f.Close()
		sc := bufio.NewScanner(f)
		for sc.Scan() {
			fields := strings.Fields(sc.Text())
			if len(fields) >= 2 && filepath.Clean(fields[1]) == want {
				return ""
			}
		}
	}
	return fmt.Sprintf("blocked: %s is not a mounted filesystem; mount it first (this script never mounts or formats anything)", dir)
}
