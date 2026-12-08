package stack

import (
	"path/filepath"
	"strings"
	"testing"
)

// SI-FR-12: an env:KEY entry is accepted beside OWNER/REPO entries.
func TestLoadReposEnvKey(t *testing.T) {
	root := t.TempDir()
	writeStack(t, root, "qbt", fieldsText("", "")+"repos = [\"env:CORE_ZONE_URL\", \"acme/tools\"]\n")
	stacks, errs := Load(root)
	if len(errs) != 0 || len(stacks) != 1 {
		t.Fatalf("stacks %d errors %v", len(stacks), errs)
	}
	if got := stacks[0].Repos; len(got) != 2 || got[0] != "env:CORE_ZONE_URL" || got[1] != "acme/tools" {
		t.Errorf("repos = %v", got)
	}
}

// SI-FR-13: env_found is optional and read as given; a stack without it has none.
func TestLoadEnvFound(t *testing.T) {
	root := t.TempDir()
	writeStack(t, root, "qbt", fieldsText("", "")+"env_found = [\"QBT_PASSWORD\"]\n")
	writeStack(t, root, "plain", strings.ReplaceAll(fieldsText("", ""), "qbt", "plain"))
	stacks, errs := Load(root)
	if len(errs) != 0 || len(stacks) != 2 {
		t.Fatalf("stacks %d errors %v", len(stacks), errs)
	}
	if len(stacks[0].EnvFound) != 0 {
		t.Errorf("no env_found key gives %v, want none", stacks[0].EnvFound)
	}
	if got := stacks[1].EnvFound; len(got) != 1 || got[0] != "QBT_PASSWORD" {
		t.Errorf("env_found = %v", got)
	}
}

// SI-FR-13: a key in env_found that is not in env is a load error on its line, and names the stack.
func TestLoadEnvFoundNotInEnv(t *testing.T) {
	root := t.TempDir()
	writeStack(t, root, "qbt", fieldsText("", "")+"env_found = [\"NOPE\"]\n")
	msg := loadOnly(t, root)
	if !strings.Contains(msg, filepath.Join(root, "qbt", "stack.toml")+":9: env_found") ||
		!strings.Contains(msg, "NOPE") || !strings.Contains(msg, "qbt") {
		t.Errorf("error %q, want the file, line 9, env_found, NOPE and qbt", msg)
	}
}
