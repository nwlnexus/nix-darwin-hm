# Progress: nwlnexus/nix-darwin-hm#217 rust: cargo-sweep runs only on macOS (launchd); Linux hosts never sweep target dirs

- **Issue:** `https://github.com/nwlnexus/nix-darwin-hm/issues/217`
- **Branch / worktree:** `fix/217-linux-cargo-sweep` in `.worktrees/217-linux-cargo-sweep`
- **Session:** `personal-nix-darwin-hm-217`; registered: yes
- **Started:** 2026-12-21 23:30 EST · **Turn cap:** 20
- **Draft PR:** not yet

## Goal

```text
/goal On Linux, a home-manager systemd.user service and timer run the same cargo-sweep-scheduled weekly, with the same 30-day rule and the same log dir; after a switch `systemctl --user list-timers` shows the cargo-sweep timer and one manual run logs to ~/.cache/cargo-sweep; macOS is unchanged. Checks: `just test` prints [] and exits 0; `nix fmt -- --fail-on-change` exits 0; `just check-darwin` prints "unchanged vs origin/main"; the built Linux unit's ExecStart scripts run by hand exit 0 and log; post-switch timer check by the owner. Progress file docs/progress/2026-12-21-217-linux-cargo-sweep.md is current until its removal. Or stop after 20 turns.
```

## Done-when checks

| # | Check (command) | Expected result | Last result | Commit |
| --- | --- | --- | --- | --- |
| 1 | `just test` | prints `[]`, exit 0 | not run | |
| 2 | `nix fmt -- --fail-on-change` | exit 0 | not run | |
| 3 | `just check-darwin` | `darwin nwl-mstudio: unchanged vs origin/main` | not run | |
| 4 | `nix eval --raw '.#homeConfigurations."nwilliams-lucas@ai-agent-host".config.systemd.user.timers.cargo-sweep.Timer.OnCalendar'` | `Sun 11:00` | not run | |
| 5 | Run the service's ExecStart scripts from the built store paths by hand | exit 0, sweep output printed | not run | |
| 6 | After a switch (owner): `systemctl --user list-timers` shows `cargo-sweep.timer`; `systemctl --user start cargo-sweep.service` writes `~/.cache/cargo-sweep/systemd.out.log` | timer listed, log written | not run | |

## Plan

### Blast radius

Blast radius: no usable index (the GitNexus index covers the TypeScript and shell tooling, not Nix; `impact` on
`modules/rust/rust.nix` returns UNKNOWN). Text search: the only importer is `modules/profiles/dev.nix`.

### Steps

| # | Step | Model | Tier | State |
| --- | --- | --- | --- | --- |
| 1 | Add the Linux systemd service and timer to `modules/rust/rust.nix`; share the log-dir activation | session model | main | todo |
| 2 | Add a Linux-only pass that removes idle ad-hoc cargo target dirs under `~/.cache` | session model | main | todo |
| 3 | Evaluation tests in `tests/standalone.nix`; docs in `docs/agents/common-tasks.md` | session model | main | todo |
| 4 | Run checks 1-5, claim-verifier, ready, merge | session model | main + claim-verifier | todo |

## Evidence log

| When | Command | Exit | Key output line | Commit |
| --- | --- | --- | --- | --- |

## Decisions

- 2026-12-21: Add step 2 beyond the issue's Done-when. Why: on a Linux agent host most stale build output sat in
  ad-hoc `CARGO_TARGET_DIR` dirs under `~/.cache`, which `cargo-sweep` never visits because no project resolves to
  them; the owner asked for a fix that stops the disk filling again.
- 2026-12-21: The post-switch check (6) goes to the owner. Why: a switch can restart the user services this
  session runs under.

## Blocked-on

- none

## Next

1. Implement step 1 in `modules/rust/rust.nix`.
