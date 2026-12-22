# Progress: nwlnexus/nix-darwin-hm#217 rust: cargo-sweep runs only on macOS (launchd); Linux hosts never sweep target dirs

- **Issue:** `https://github.com/nwlnexus/nix-darwin-hm/issues/217`
- **Branch / worktree:** `fix/217-linux-cargo-sweep` in `.worktrees/217-linux-cargo-sweep`
- **Session:** `personal-nix-darwin-hm-217`; registered: yes
- **Started:** 2026-12-21 23:30 EST · **Turn cap:** 20
- **Draft PR:** https://github.com/nwlnexus/nix-darwin-hm/pull/221

## Goal

```text
/goal On Linux, a home-manager systemd.user service and timer run the same cargo-sweep-scheduled weekly, with the same 30-day rule and the same log dir; after a switch `systemctl --user list-timers` shows the cargo-sweep timer and one manual run logs to ~/.cache/cargo-sweep; macOS is unchanged. Checks: `just test` prints [] and exits 0; `nix fmt -- --fail-on-change` exits 0; `just check-darwin` prints "unchanged vs origin/main"; the built Linux unit's ExecStart scripts run by hand exit 0 and log; post-switch timer check by the owner. Progress file docs/progress/2026-12-21-217-linux-cargo-sweep.md is current until its removal. Or stop after 20 turns.
```

## Done-when checks

| # | Check (command) | Expected result | Last result | Commit |
| --- | --- | --- | --- | --- |
| 1 | `nix shell nixpkgs#just nixpkgs#jq -c just test` | prints `[]`, exit 0 | PASS | this commit |
| 2 | `nix fmt -- --fail-on-change` | exit 0 | PASS | this commit |
| 3 | `nix shell nixpkgs#just nixpkgs#jq -c just check-darwin` | `darwin nwl-mstudio: unchanged vs origin/main` | PASS | this commit |
| 4 | `nix eval --raw '.#homeConfigurations."nwilliams-lucas@ai-agent-host".config.systemd.user.timers.cargo-sweep.Timer.OnCalendar'` | `Sun 11:00` | PASS | this commit |
| 5 | `nix shell nixpkgs#just -c just test-cargo-target-reap` | `23 passed, 0 failed`, exit 0 | PASS | this commit |
| 5b | Build both ExecStart scripts and run them with the unit's PATH under `env -i` (see Evidence) | both exit 0 | PASS | this commit |
| 6 | After a switch (owner): `systemctl --user list-timers` shows `cargo-sweep.timer`; `systemctl --user start cargo-sweep.service` writes `~/.cache/cargo-sweep/systemd.out.log` | timer listed, log written | not run: owner step after merge | |

## Plan

### Blast radius

Blast radius: no usable index (the GitNexus index covers the TypeScript and shell tooling, not Nix; `impact` on
`modules/rust/rust.nix` returns UNKNOWN). Text search: the only importer is `modules/profiles/dev.nix`.

### Steps

| # | Step | Model | Tier | State |
| --- | --- | --- | --- | --- |
| 1 | Add the Linux systemd service and timer to `modules/rust/rust.nix`; share the log-dir activation | session model | main | done |
| 2 | Add a Linux-only pass that removes idle ad-hoc cargo target dirs under `~/.cache` | session model | main | done |
| 3 | Evaluation tests in `tests/standalone.nix`; docs in `docs/agents/common-tasks.md` | session model | main | done |
| 4 | Run checks 1-5, claim-verifier, ready, merge | session model | main + claim-verifier | todo |

## Evidence log

| When | Command | Exit | Key output line | Commit |
| --- | --- | --- | --- | --- |
| 00:05 | `nix shell nixpkgs#just nixpkgs#jq -c just test` | 0 | `[]` | this commit |
| 00:05 | `nix shell nixpkgs#just -c just test-cargo-target-reap` | 0 | `20 passed, 0 failed` | this commit |
| 00:05 | `nix fmt -- --fail-on-change` | 0 | `formatted 0 files (0 changed) in 15ms` | this commit |
| 00:06 | `nix shell nixpkgs#just nixpkgs#jq -c just check-darwin` | 0 | `darwin nwl-mstudio: unchanged vs origin/main` | this commit |
| 00:06 | `nix eval --raw '.#homeConfigurations."nwilliams-lucas@ai-agent-host".config.systemd.user.timers.cargo-sweep.Timer.OnCalendar'` | 0 | `Sun 11:00` | this commit |
| 00:08 | `env -i HOME=$HOME PATH=<unit PATH> <store>/cargo-sweep-scheduled/bin/cargo-sweep-scheduled` | 0 | `sweeping per-worktree target dirs under /home/nwilliams-lucas/projects (artifacts unused > 30 days)` | this commit |
| 00:08 | `env -i HOME=$HOME PATH=<unit PATH> <store>/cargo-target-reap/bin/cargo-target-reap` | 0 | (no output: no idle target dir on the host; the cargo registry cache under `~/.cache` stayed) | this commit |
| 00:09 | `nix run nixpkgs#shellcheck -- -s bash modules/rust/cargo-target-reap.sh tests/cargo-target-reap.sh` | 0 | (no findings) | this commit |
| 00:10 | gitnexus `detect_changes` scope staged | - | `changed_count: 2, affected_count: 0, risk_level: low` (two doc sections; Nix is not indexed) | this commit |

| 00:20 | claim-verifier on 8f54a75 | - | `VERDICT: PASS` (checks 1-5b; check 6 not claimed). Notes: a root that is a target dir would be removed whole; `rm` could cross a mount | 8f54a75 |
| 00:28 | `nix shell nixpkgs#just -c just test-cargo-target-reap` | 0 | `23 passed, 0 failed` | this commit |

## Decisions

- 2026-12-21: Add step 2 beyond the issue's Done-when. Why: on a Linux agent host most stale build output sat in
  ad-hoc `CARGO_TARGET_DIR` dirs under `~/.cache`, which `cargo-sweep` never visits because no project resolves to
  them; the owner asked for a fix that stops the disk filling again.
- 2026-12-21: The post-switch check (6) goes to the owner. Why: a switch can restart the user services this
  session runs under.

- 2026-12-21: The reaper requires `.rustc_info.json` or a profile-dir `.cargo-lock` beside cargo's `CACHEDIR.TAG`.
  Why: the first version matched on the tag alone, and a real run on the host showed it would treat a `CARGO_HOME`
  registry cache under `~/.cache` as a target dir. The script moved to its own file with a behaviour test in CI.
- 2026-12-21: Idle threshold 14 days, whole-dir removal, roots `~/.cache` and `~/projects/.cache`, depth 4.

- 2026-12-21: After the verifier's notes the reaper skips a root itself and removes with `--one-file-system`.
  mtime-only idleness and whole-dir removal stay as designed and are documented in the script header.
- 2026-12-21: The PR says `Refs #217`, not `Closes`. Why: Done-when bullet 2 (post-switch) is an owner step.

## Blocked-on

- none

## Next

1. Wait for CI on PR #221, call the claim-verifier, remove this file, ready the PR and add the `automerge` label.
2. After merge: hand the owner the switch and the two post-switch commands (check 6).
