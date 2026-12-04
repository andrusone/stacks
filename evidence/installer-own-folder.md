# Evidence: the installer takes every location from the folder the script is in (ST420)

**Story:** ST420 (workbench) · **Outcome:** OC20 · **Serves:** SI-FR-05
**Branch:** st420-the-installer-takes-every-location-from-the-folder, from main 81ad2aa
**Result:** review. `mise run check` is green on this branch.

## What changed

- `setup-stacks.sh` exports `STACKS_CLONE="$ROOT"` (the clone it runs from).
- `cmd/setup-stacks/main.go`: `run()` reads `STACKS_CLONE`; without it prints `error: STACKS_CLONE is not set; run setup-stacks.sh` and exits 1. `HOME` is no longer read.
- `cmd/setup-stacks/dryrun.go`: `realEnv(clone)`; `Config.CloneDir` is the clone.
- `internal/installer/help.go`: `StacksDir(env, clone)` returns `$STACKS_CLONE/stacks` unless `STACKS_DIR` is set.
- Tests moved from `/home/tester/src/stacks` to temp clones; `TestRunWithoutCloneStops` added.
- `tests/no-stack-names.test.sh`: `run_help` sets `STACKS_CLONE="$ROOT"`.
- `mise.toml`: `tests/installer-own-folder.test.sh` added to the `check` task.
- `docs/SPEC-installer.md`: the sentence naming `~/src/stacks/stacks` now says the `stacks/` folder of the clone the script runs from.
- `tests/installer-own-folder.test.sh` (new, 39 lines, shellcheck clean).

## Check

- Grep from Done when (`grep -rn 'src.*stacks' cmd internal setup-stacks.sh stacks`): no output.
- Fixed home paths in the stack steps (`stacks/*/install`, `install.d`, `check`, `check.d`; grep for `HOME`, `~/`, `/home/`, `src/stacks`): none. The list in the evidence is empty; no step needed a change.
- `go vet ./...` clean. `go test ./...`: every package `ok`.
- `mise run check` (full task, rc 0). Docker-dependent `plex-config` skipped (no docker). `tests/no-stack-names.test.sh` and `tests/installer-own-folder.test.sh` are both in the run and pass (`ok: no-stack-names.test`, `ok installer-own-folder`).
- `shellcheck setup-stacks.sh tests/installer-own-folder.test.sh tests/no-stack-names.test.sh`: clean.

Line ceiling: outside tests the change adds 17 lines (`setup-stacks.sh` 2, `main.go`, `dryrun.go`, `help.go`, `mise.toml` 1, `docs/SPEC-installer.md` 1). Under 60.

## How to see it

```
bash tests/installer-own-folder.test.sh          # ok installer-own-folder
bash tests/no-stack-names.test.sh                # ok: no-stack-names.test
env -u STACKS_CLONE go run ./cmd/setup-stacks --help   # error: STACKS_CLONE is not set; run setup-stacks.sh, exit 1
```

The test copies `stacks/`, `cmd/`, `internal/`, `setup-stacks.sh`, `go.mod` and `go.sum` to a temp folder (not under `$HOME/src`), runs `git init` there, and runs with `STACKS_DIR` unset and `HOME` set to an empty folder. `--help` lists the copy's `monitor` stack. `--stack monitor` (dry run) blocks with `the stacks clone <copy> has uncommitted changes`, which proves the program read the copy as its clone. Go's cache and module cache paths are passed in, so the build runs offline.

## Deviations from the story's Touches

- The test copies `cmd/`, `internal/`, `go.mod` and `go.sum` as well as `stacks/` and the script, because the script builds `./cmd/setup-stacks`, so a copy without them cannot run.
- `cmd/setup-stacks/main_test.go` changed; it is in Touches after the architect's widening (4f6c4da).

## Sessions

| Role | Model | Start | End | Credits | Tokens in/out | Compactions | check runs (red/total) | Obstacle min |
|---|---|---|---|---|---|---|---|---|
| builder | small (Haiku-class) | 2026-12-04 | 2026-12-04 | | | 0 | 1/2 (no-stack-names red, then green after `STACKS_CLONE` was set) | 0 |
