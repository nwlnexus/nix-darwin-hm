{
  config,
  pkgs,
  lib,
  ...
}:
# Global Rust tooling and hygiene for dev machines.
#
# This module does NOT install a Rust toolchain -- `rustup` (from base.nix)
# owns that, and it makes juggling toolchains far easier than a pinned Nix
# derivation would. What we template here are the *global settings* every dev
# machine should share, plus the tools and the scheduled job (launchd on macOS,
# a systemd user timer on Linux) that keep `target/` bloat from silently eating
# hundreds of GB (the concrete incident: two Rust repos held ~51 GB of stale
# `target/` between them).
#
# Enabled fleet-wide via `d.profiles.dev.rust.enable` (see modules/profiles.nix,
# which defaults it to follow the dev profile) and imported from
# modules/profiles/dev.nix.
let
  # Build output stays in each worktree's own `target/` (cargo's default). A
  # single shared `[build] target-dir` let parallel worktrees of one workspace
  # reuse each other's build-script output (stale generated code, false clippy
  # failures), so there is deliberately no global target-dir and no global
  # CARGO_TARGET_DIR. Do not add either back.
  #
  # Pre-change builds live in this legacy shared dir; the sweep below keeps
  # trimming it until it is gone (delete it by hand once nothing needs it).
  legacyCargoCacheDir = "${config.home.homeDirectory}/projects/.cache/cargo";

  sweepLogDir = "${config.home.homeDirectory}/.cache/cargo-sweep";

  # Time-based sweep. cargo-sweep walks `$HOME/projects` for Rust projects (dirs
  # with a Cargo.toml, worktrees included) and resolves each one's target dir
  # through `cargo metadata`, so the per-worktree `target/` dirs are swept
  # directly. A second pass per legacy shared target dir (no Cargo.toml beside
  # it) runs with CARGO_TARGET_DIR set, and only while such a dir still exists.
  # `cargo` comes from the launchd PATH (/run/current-system/sw/bin, rustup).
  cargo-sweep-scheduled = pkgs.writeShellApplication {
    name = "cargo-sweep-scheduled";
    runtimeInputs = [ pkgs.cargo-sweep ];
    text = ''
      projects="$HOME/projects"
      [ -d "$projects" ] || exit 0

      echo "sweeping per-worktree target dirs under $projects (artifacts unused > 30 days)"
      cargo-sweep sweep --recursive --time 30 "$projects" || true

      for tdir in ${lib.escapeShellArg legacyCargoCacheDir}/target* "$HOME"/.cache/cargo/target*; do
        [ -d "$tdir" ] || continue
        echo "sweeping legacy shared dir $tdir (artifacts unused > 30 days)"
        CARGO_TARGET_DIR="$tdir" cargo-sweep sweep --recursive --time 30 "$projects" || true
      done
    '';
  };

  # Linux only: cargo-sweep never visits the ad-hoc target dirs agent sessions
  # create outside any project (CARGO_TARGET_DIR=~/.cache/<name>); those are
  # what filled the disk on the agent host (#217). This second pass removes the
  # idle ones. Rules and the match are in the script; behaviour tests in
  # tests/cargo-target-reap.sh.
  cargo-target-reap = pkgs.writeShellApplication {
    name = "cargo-target-reap";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
    ];
    text = builtins.readFile ./cargo-target-lib.sh + builtins.readFile ./cargo-target-reap.sh;
  };

  # Linux only: every agent session's worktree builds its own target/, and the
  # 30-day sweep lets those of merged pull requests pile up. This daily pass
  # removes the target dirs (nothing else) of linked worktrees that are finished
  # and not in use. Rules in the script; behaviour tests in
  # tests/worktree-target-reap.sh.
  worktree-target-reap = pkgs.writeShellApplication {
    name = "worktree-target-reap";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.gawk
      pkgs.git
      pkgs.gnugrep
      pkgs.gnused
      pkgs.openssh
    ];
    text = builtins.readFile ./cargo-target-lib.sh + builtins.readFile ./worktree-target-reap.sh;
  };
in
lib.mkMerge [
  {
    # sccache + cargo-sweep are helper tools, not the toolchain. sccache is
    # installed and size-capped, but intentionally NOT wired as a global
    # RUSTC_WRAPPER: that disables incremental compilation, which hurts the
    # fast edit/rebuild loop. Opt a project in when you want shared caching --
    # e.g. add to its .cargo/config.toml:  [build] rustc-wrapper = "sccache"
    # (or export RUSTC_WRAPPER=sccache in that repo's direnv).
    home.packages = [
      pkgs.sccache
      pkgs.cargo-sweep
    ];

    home.sessionVariables = {
      # Cap the sccache cache so it cannot grow without bound.
      SCCACHE_CACHE_SIZE = "10G";
    };

    # Ensure the log dir exists before launchd or systemd tries to write into it.
    home.activation.cargoSweepLogDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      mkdir -p ${lib.escapeShellArg sweepLogDir}
    '';
  }

  # launchd + the reclaim helper are macOS-only; Linux gets the systemd timer
  # in the block below.
  (lib.mkIf pkgs.stdenv.isDarwin {
    # On-demand "give me space back" button, ready on every dev machine.
    # Non-destructive (regenerable caches only); see the script for details.
    home.file.".local/bin/reclaim-disk" = {
      source = ./reclaim-disk.sh;
      executable = true;
    };

    # Weekly sweep: Sundays at 11:00. Removes build artifacts untouched for
    # 30+ days without forcing rebuilds of anything you are actively working on.
    launchd.agents.cargo-sweep = {
      enable = true;
      config = {
        ProgramArguments = [ "${cargo-sweep-scheduled}/bin/cargo-sweep-scheduled" ];
        StartCalendarInterval = [
          {
            Weekday = 0;
            Hour = 11;
            Minute = 0;
          }
        ];
        EnvironmentVariables = {
          HOME = config.home.homeDirectory;
          PATH = lib.concatStringsSep ":" [
            "/etc/profiles/per-user/${config.home.username}/bin"
            "/run/current-system/sw/bin"
            "/nix/var/nix/profiles/default/bin"
            "/usr/bin"
            "/bin"
            "/usr/sbin"
            "/sbin"
          ];
        };
        RunAtLoad = false;
        StandardOutPath = "${sweepLogDir}/launchd.out.log";
        StandardErrorPath = "${sweepLogDir}/launchd.err.log";
      };
    };
  })

  # Linux (agent hosts, NixOS): the same weekly sweep as a systemd user timer,
  # Sundays at 11:00, plus the idle ad-hoc target dir pass. Without it nothing
  # on Linux ever removed build output (#217).
  (lib.mkIf pkgs.stdenv.isLinux {
    systemd.user.services.cargo-sweep = {
      Unit.Description = "Sweep stale Rust build output (cargo-sweep, then idle ad-hoc target dirs)";
      Service = {
        Type = "oneshot";
        ExecStart = [
          "${cargo-sweep-scheduled}/bin/cargo-sweep-scheduled"
          "${cargo-target-reap}/bin/cargo-target-reap"
        ];
        # `cargo` is the rustup shim; cargo-sweep runs `cargo metadata` per project.
        Environment = [
          "PATH=${
            lib.concatStringsSep ":" [
              "${config.home.homeDirectory}/.cargo/bin"
              "${config.home.profileDirectory}/bin"
              "/nix/var/nix/profiles/default/bin"
              "/run/current-system/sw/bin"
              "/usr/bin"
              "/bin"
            ]
          }"
        ];
        StandardOutput = "append:${sweepLogDir}/systemd.out.log";
        StandardError = "append:${sweepLogDir}/systemd.err.log";
        # Background housekeeping: stay out of the way of live builds.
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };

    systemd.user.timers.cargo-sweep = {
      Unit.Description = "Weekly sweep of stale Rust build output";
      Timer = {
        OnCalendar = "Sun 11:00";
        # A host that was off on Sunday sweeps at its next boot.
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };

    # Daily: the cargo target dirs of merged, idle worktrees.
    systemd.user.services.worktree-target-reap = {
      Unit.Description = "Remove the cargo target dirs of finished git worktrees";
      Service = {
        Type = "oneshot";
        ExecStart = "${worktree-target-reap}/bin/worktree-target-reap";
        StandardOutput = "append:${sweepLogDir}/worktree-target-reap.out.log";
        StandardError = "append:${sweepLogDir}/worktree-target-reap.err.log";
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };

    systemd.user.timers.worktree-target-reap = {
      Unit.Description = "Daily removal of finished git worktrees' cargo target dirs";
      Timer = {
        OnCalendar = "*-*-* 05:40";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  })
]
