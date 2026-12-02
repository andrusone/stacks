# stacks

Each service in the homelab runs on its own VM, declared in one stack map and deployed with one command. This repo replaces the stack part of the `network` repo; `network` stays as the reference for the standards it carries forward.

**Status:** spec accepted 2026-11-14. The repo holds the installer (`setup-stacks.sh`), the monitor stack (`stacks/monitor/`) and the specs in `docs/`. The older specs are retired; see [docs/RETIRED.md](docs/RETIRED.md).

- Spec: [docs/SPEC-stacks.md](docs/SPEC-stacks.md) (serves workbench:OC2)
- Installer spec: [docs/SPEC-installer.md](docs/SPEC-installer.md) (serves workbench:OC20)
- Monitor stack runbook: [docs/RUNBOOK-stack-monitor.md](docs/RUNBOOK-stack-monitor.md) (serves workbench:OC21). It runs the installer with `setup-stacks.sh --stack monitor`.
- Outcomes and stories live in the workbench: `../workbench/outcomes/` (OC2–OC6, project `network`)
