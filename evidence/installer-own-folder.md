# Evidence: the installer takes every location from the folder the script is in (ST420)

**Story:** ST420 (workbench) · **Outcome:** OC20 · **Serves:** SI-FR-05
**Branch:** st420-the-installer-takes-every-location-from-the-folder, from main 81ad2aa
**Result:** blocked. One test outside this story's Touches needs one line changed (see Blocked).

## What changed

- `setup-stacks.sh` exports `STACKS_CLONE="$ROOT"` (the clone it runs from).
- `cmd/setup-stacks/main.go`: `run()` reads `STACKS_CLONE`; without it prints `error: STACKS_CLONE is not set; run setup-stacks.sh` and exits 1. `HOME` is no longer read.
- `cmd/setup-stacks/dryrun.go`: `realEnv(clone)`; `Config.CloneDir` is the clone.
- `internal/installer/help.go`: `StacksDir(env, clone)` returns `$STACKS_CLONE/stacks` unless `STACKS_DIR` is set.
- Tests moved from `/home/tester/src/stacks` to temp clones; `TestRunWithoutCloneStops` added.
- `docs/SPEC-installer.md`: the sentence naming `~/src/stacks/stacks` now says the `stacks/` folder of the clone the script runs from.
- `tests/installer-own-folder.test.sh` (new, 39 lines, shellcheck clean).

## Check

Grep from Done when (`grep -rn 'src.*stacks' cmd internal setup-stacks.sh stacks`): no output.

`go vet ./...` clean. `go test ./...`: every package `ok` (cmd/health, cmd/setup-stacks, health-test, internal/gatusconf, internal/healthfile, internal/installer, internal/record, internal/stack).

Shell tests that run the installer:

| test | result |
|---|---|
| tests/make-stacks.test.sh | PASS |
| tests/monitor-stack.test.sh | PASS |
| tests/core-stack.test.sh | PASS |
| tests/plex-stack.test.sh | PASS |
| tests/qbt-stack.test.sh | PASS |
| tests/installer-own-folder.test.sh | PASS (`ok installer-own-folder`) |
| tests/no-stack-names.test.sh | **FAIL**: `error: STACKS_CLONE is not set; run setup-stacks.sh` (it runs the built binary directly) |

`shellcheck setup-stacks.sh tests/installer-own-folder.test.sh`: clean.

Line ceiling: outside tests the change adds 2 lines to `setup-stacks.sh` and a few to `main.go`, `dryrun.go`, `help.go`. Far under 60.

## How to see it

```
bash tests/installer-own-folder.test.sh          # ok installer-own-folder
env -u STACKS_CLONE go run ./cmd/setup-stacks --help   # error: STACKS_CLONE is not set; run setup-stacks.sh, exit 1
```

The test copies `stacks/`, `cmd/`, `internal/`, `setup-stacks.sh`, `go.mod` and `go.sum` to a temp folder (not under `$HOME/src`), runs `git init` there, and runs with `STACKS_DIR` unset and `HOME` set to an empty folder. `--help` lists the copy's `monitor` stack. `--stack monitor` (dry run) blocks with `the stacks clone <copy> has uncommitted changes`, which proves the program read the copy as its clone. Go's cache and module cache paths are passed in, so the build runs offline.

## Deviations from the story's Touches

- The test copies `cmd/`, `internal/`, `go.mod` and `go.sum` as well as `stacks/` and the script, because the script builds `./cmd/setup-stacks`, so a copy without them cannot run.
- Changed but **not in Touches**: `cmd/setup-stacks/main_test.go`. `run()` now needs `STACKS_CLONE`, so the existing `helpWith` and `TestHelpEmptyFolder` set it, and `TestRunWithoutCloneStops` was added.
- Not changed, **not in Touches**: `tests/no-stack-names.test.sh` runs `$BIN` directly with `STACKS_DIR` and no `STACKS_CLONE`, so it now fails (see Blocked).
- `mise.toml` is not in Touches, so `tests/installer-own-folder.test.sh` is not yet run by `mise run check`. It was run by hand.

## Blocked

1. `tests/no-stack-names.test.sh` line 19 (`run_help`) and line 33 need `STACKS_CLONE` set (for example `STACKS_CLONE="$ROOT"` on the `$BIN` call). Without it `mise run check` is red. Needs the file added to Touches, or the architect's decision.
2. `mise.toml` needs `bash tests/installer-own-folder.test.sh` added to the check, so the new test is part of `mise run check`. Needs `mise.toml` added to Touches.
3. `cmd/setup-stacks/main_test.go` is changed (see above). Needs adding to Touches, or the architect to accept it.

`mise run check` was not run here in full (it includes Docker and Python steps outside this story). The commands above are the parts that touch this story.

## Sessions

| Role | Model | Start | End | Credits | Tokens in/out | Compactions | check runs (red/total) | Obstacle min |
|---|---|---|---|---|---|---|---|---|
| builder | small (Haiku-class) | 2026-12-04 | 2026-12-04 | | | 0 | 0/0 (go test and shell tests run by hand) | 0 |
