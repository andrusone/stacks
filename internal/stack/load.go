package stack

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/BurntSushi/toml"
)

// required are the fields every stack.toml must have, in the order the
// spec lists them.
var required = []string{"name", "meaning", "version", "user", "units", "ports", "nas_paths", "env"}

// Load reads <stacksDir>/<name>/stack.toml for every subfolder, sorted by
// name. A missing or empty stacksDir gives no stacks and no error. A stack
// with a problem is left out of the result and gives one error, which starts
// with the file path and the line.
func Load(stacksDir string) ([]Stack, []error) {
	entries, err := os.ReadDir(stacksDir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, []error{fmt.Errorf("%s:1: %w", stacksDir, err)}
	}
	var stacks []Stack
	var errs []error
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		s, err := loadOne(filepath.Join(stacksDir, e.Name()), e.Name())
		if err != nil {
			errs = append(errs, err)
			continue
		}
		stacks = append(stacks, s)
	}
	return stacks, errs
}

// loadOne reads and checks the stack.toml in dir, a folder named folder.
func loadOne(dir, folder string) (Stack, error) {
	path := filepath.Join(dir, file)
	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return Stack{}, fmt.Errorf("%s: no %s", dir, file)
	}
	if err != nil {
		return Stack{}, fmt.Errorf("%s:1: %w", path, err)
	}
	text := string(data)
	var raw map[string]any
	if _, err := toml.Decode(text, &raw); err != nil {
		var pe toml.ParseError
		if errors.As(err, &pe) {
			return Stack{}, fmt.Errorf("%s:%d: %s", path, parseLine(text, pe), parseMessage(pe))
		}
		return Stack{}, fmt.Errorf("%s:1: %w", path, err)
	}

	d := &decoder{path: path, lines: strings.Split(text, "\n"), raw: raw}
	for _, key := range required {
		if _, ok := raw[key]; !ok {
			return Stack{}, fmt.Errorf("%s:1: missing required field %q", path, key)
		}
	}
	s := Stack{Dir: dir}
	s.Name = d.str("name")
	if d.err == nil && s.Name != folder {
		d.fail("name", "name %q does not match its folder %q", s.Name, folder)
	}
	s.Meaning = d.str("meaning")
	s.Version = d.str("version")
	s.User = d.str("user")
	s.Units = d.strs("units")
	s.Ports = d.ints("ports")
	s.NasPaths = d.strs("nas_paths")
	s.Env = d.strs("env")
	s.EnvFound = d.envFound("env_found", s.Name, s.Env)
	s.Repos = d.repos("repos")
	if d.err != nil {
		return Stack{}, d.err
	}
	return s, nil
}

// parseLine is the line a TOML parse error is on. It is counted from the
// error's byte offset, not taken from Position.Line: that is the lexer's
// running count, one too high for an error raised at a newline and one too
// low for an unexpected end of file that has no final newline.
func parseLine(text string, pe toml.ParseError) int {
	start := min(max(pe.Position.Start, 0), len(text))
	return strings.Count(text[:start], "\n") + 1
}

// parseMessage is the library's text for a parse error. Errors made from a Go
// error keep that text in an unexported field and leave Message empty, so it
// is taken from Error(), which reads "toml: line N (last key K): text".
func parseMessage(pe toml.ParseError) string {
	if pe.Message != "" {
		return pe.Message
	}
	msg := strings.TrimPrefix(pe.Error(), fmt.Sprintf("toml: line %d", pe.Position.Line))
	if pe.LastKey != "" {
		msg = strings.TrimPrefix(msg, fmt.Sprintf(" (last key %q)", pe.LastKey))
	}
	return strings.TrimPrefix(msg, ": ")
}

// decoder reads typed values from a parsed stack.toml. The first problem is
// kept in err and later reads return zero values, so one stack gives one error.
type decoder struct {
	path  string
	lines []string
	raw   map[string]any
	err   error
}

// fail records a problem on the line that defines key.
func (d *decoder) fail(key, format string, args ...any) {
	if d.err == nil {
		d.err = fmt.Errorf("%s:%d: %s", d.path, d.line(key), fmt.Sprintf(format, args...))
	}
}

// line finds the line of a top-level key. The library gives no positions for
// values, so this scans the text up to the first table header. It is 1 when
// the key is not found.
func (d *decoder) line(key string) int {
	for i, l := range d.lines {
		t := strings.TrimSpace(l)
		if strings.HasPrefix(t, "[") {
			break
		}
		if k, _, ok := strings.Cut(t, "="); ok && strings.Trim(strings.TrimSpace(k), `"'`) == key {
			return i + 1
		}
	}
	return 1
}

func (d *decoder) str(key string) string {
	if d.err != nil {
		return ""
	}
	v, ok := d.raw[key].(string)
	if !ok {
		d.fail(key, "%s must be a string", key)
	}
	return v
}

func (d *decoder) strs(key string) []string {
	if d.err != nil {
		return nil
	}
	items, ok := d.raw[key].([]any)
	out := make([]string, 0, len(items))
	for _, it := range items {
		s, isStr := it.(string)
		if !isStr {
			ok = false
			break
		}
		out = append(out, s)
	}
	if !ok {
		d.fail(key, "%s must be a list of strings", key)
		return nil
	}
	return out
}

// repoPattern is one OWNER/REPO: two names of letters, digits, dots, dashes and underscores.
var repoPattern = regexp.MustCompile(`^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$`)

// envRepoPattern is one env:KEY: the name of a key in the stack's env file (SI-FR-12).
var envRepoPattern = regexp.MustCompile(`^env:[A-Za-z_][A-Za-z0-9_]*$`)

// repos reads the optional list of OWNER/REPO strings. A missing key gives none; each entry must match repoPattern.
func (d *decoder) repos(key string) []string {
	if d.err != nil {
		return nil
	}
	if _, ok := d.raw[key]; !ok {
		return nil
	}
	list := d.strs(key)
	for _, r := range list {
		if !repoPattern.MatchString(r) && !envRepoPattern.MatchString(r) {
			d.fail(key, "%s entry %q must be OWNER/REPO or env:KEY", key, r)
			return nil
		}
	}
	return list
}

// envFound reads the optional list of keys the stack fills in itself (SI-FR-13). Each must be a key of env.
func (d *decoder) envFound(key, stackName string, env []string) []string {
	if d.err != nil {
		return nil
	}
	if _, ok := d.raw[key]; !ok {
		return nil
	}
	list := d.strs(key)
	for _, k := range list {
		if !slices.Contains(env, k) {
			d.fail(key, "%s key %q is not in env of stack %s", key, k, stackName)
			return nil
		}
	}
	return list
}

func (d *decoder) ints(key string) []int {
	if d.err != nil {
		return nil
	}
	items, ok := d.raw[key].([]any)
	out := make([]int, 0, len(items))
	for _, it := range items {
		n, isInt := it.(int64)
		if !isInt {
			ok = false
			break
		}
		out = append(out, int(n))
	}
	if !ok {
		d.fail(key, "%s must be a list of integers", key)
		return nil
	}
	return out
}
