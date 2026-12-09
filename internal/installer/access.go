package installer

import (
	"bytes"
	"context"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"strings"
	"time"
)

// accessTimeout bounds each read-access test (SI-FR-12). A variable so a test can shorten it.
var accessTimeout = 20 * time.Second

// accessLines tests read access to each repository the stack declares (SI-FR-12), in order, one blocked: line
// per repository that fails. An env:KEY entry with no value, or with the example.env placeholder, is skipped:
// the stack's own step refuses those. It changes nothing on disk.
func accessLines(in BlockerInput) []string {
	var out []string
	for _, repo := range in.Stack.Repos {
		addr, name := repoAddress(repo, in.EnvFile)
		if addr == "" || isPlaceholder(repo, addr, in.ExampleEnv) {
			continue
		}
		if why := readAccessError(in.Git, addr); why != "" {
			out = append(out, fmt.Sprintf("blocked: cannot read %s: %s; %s", name, why, accessHint(addr)))
		}
	}
	return out
}

// isPlaceholder reports whether repo is env:KEY and its value equals the value of KEY in the stack's example.env.
func isPlaceholder(repo, addr, exampleEnv string) bool {
	key, isEnv := strings.CutPrefix(repo, "env:")
	if !isEnv {
		return false
	}
	data, err := os.ReadFile(exampleEnv)
	if err != nil {
		return false
	}
	return envValues(data)[key] == addr
}

// accessHint says what to do about an unreadable address: git-access.sh sets up github.com access only, so other
// addresses get a plain check instead.
func accessHint(addr string) string {
	if onGitHub(addr) {
		return "run machine's git-access.sh --role personal --skip repo,repos"
	}
	return "check the address and that this machine can reach it"
}

// onGitHub reports whether addr names github.com as its host, for URL and scp-style git addresses.
func onGitHub(addr string) bool {
	if u, err := url.Parse(addr); err == nil && u.Host != "" {
		return u.Hostname() == "github.com"
	}
	host, _, _ := strings.Cut(addr, ":")
	if i := strings.LastIndex(host, "@"); i >= 0 {
		host = host[i+1:]
	}
	return host == "github.com"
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
