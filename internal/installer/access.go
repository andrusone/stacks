package installer

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"time"
)

// accessTimeout bounds each read-access test (SI-FR-12). A variable so a test can shorten it.
var accessTimeout = 20 * time.Second

// accessLines tests read access to each repository the stack declares (SI-FR-12), in order, one blocked: line
// per repository that fails. An env:KEY entry with no value is skipped. It changes nothing on disk.
func accessLines(in BlockerInput) []string {
	var out []string
	for _, repo := range in.Stack.Repos {
		addr, name := repoAddress(repo, in.EnvFile)
		if addr == "" {
			continue
		}
		if why := readAccessError(in.Git, addr); why != "" {
			out = append(out, fmt.Sprintf("blocked: cannot read %s: %s; run machine's git-access.sh --role personal", name, why))
		}
	}
	return out
}

// repoAddress is the git address a repos entry is tested at, and the name its blocked: line gives. OWNER/REPO is
// on github.com. env:KEY is the address held by KEY in envFile, as envBlockers reads it; "" when absent or empty.
func repoAddress(repo, envFile string) (addr, name string) {
	key, isEnv := strings.CutPrefix(repo, "env:")
	if !isEnv {
		return "https://github.com/" + repo, repo
	}
	data, err := os.ReadFile(envFile)
	if err != nil {
		return "", repo
	}
	addr = envValues(data)[key]
	return addr, addr
}

// readAccessError runs git ls-remote on the address as the account the installer runs as, with git never
// allowed to prompt. It returns "" when git can read it, else git's last error line, or a timeout note.
func readAccessError(git, addr string) string {
	if git == "" {
		git = "git"
	}
	ctx, cancel := context.WithTimeout(context.Background(), accessTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, git, "ls-remote", addr, "HEAD")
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
