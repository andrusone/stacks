package installer

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"time"
)

// accessTimeout bounds each read-access test (SI-FR-12). A variable so a test can shorten it.
var accessTimeout = 20 * time.Second

// accessLines tests read access to each repository the stack declares (SI-FR-12), in order, one blocked: line
// per repository that fails. It changes nothing on disk.
func accessLines(in BlockerInput) []string {
	var out []string
	for _, repo := range in.Stack.Repos {
		if why := readAccessError(in.Git, repo); why != "" {
			out = append(out, fmt.Sprintf("blocked: cannot read %s: %s; run machine's git-access.sh --role personal", repo, why))
		}
	}
	return out
}

// readAccessError runs git ls-remote on the repository as the account the installer runs as, with git never
// allowed to prompt. It returns "" when git can read it, else git's last error line, or a timeout note.
func readAccessError(git, repo string) string {
	if git == "" {
		git = "git"
	}
	ctx, cancel := context.WithTimeout(context.Background(), accessTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, git, "ls-remote", "https://github.com/"+repo, "HEAD")
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0")
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	err := cmd.Run()
	if err == nil {
		return ""
	}
	if ctx.Err() == context.DeadlineExceeded {
		return fmt.Sprintf("timed out after %s", accessTimeout)
	}
	return lastLine(stderr.String(), err)
}
