# Standalone home-manager output for Linux agent hosts.
{ flake, lib }:
let
  hmc = flake.homeConfigurations."nwilliams-lucas@ai-agent-host";
  hm = hmc.config;
in
{
  testStandaloneEvaluates = {
    expr = lib.hasSuffix ".drv" hmc.activationPackage.drvPath;
    expected = true;
  };
  testHomeDirectory = {
    expr = hm.home.homeDirectory;
    expected = "/home/nwilliams-lucas";
  };
  testGenericLinux = {
    expr = hm.targets.genericLinux.enable;
    expected = true;
  };
  # d.shell aliases from home/cli/git/ui.nix reach home.shellAliases.
  testShellAliasesApplied = {
    expr = hm.home.shellAliases.gi or null;
    expected = "lazygit";
  };
  testBuiltinAliases = {
    expr = hm.home.shellAliases."..";
    expected = "cd ..";
  };
  testShellPrograms = {
    expr = [
      hm.programs.zsh.enable
      hm.programs.direnv.enable
      hm.programs.direnv.nix-direnv.enable
      hm.programs.mise.enableZshIntegration
    ];
    expected = [
      true
      true
      true
      true
    ];
  };
  # Only the personal tree .envrc is trusted on this personal-only host; nothing broader.
  testDirenvWhitelist = {
    expr = hm.programs.direnv.config.whitelist.exact;
    expected = [
      "/home/nwilliams-lucas/projects/personal/.envrc"
    ];
  };
  # ~/.zshenv used to source ~/.cargo/env; HM now owns .zshenv.
  testCargoOnPath = {
    expr = builtins.elem "/home/nwilliams-lucas/.cargo/bin" hm.home.sessionPath;
    expected = true;
  };
  # #217: Linux has no launchd, so the weekly cargo sweep is a systemd user timer; without it nothing removes
  # Rust build output on an agent host. The service runs the shared sweep, then the idle ad-hoc target dir pass.
  testCargoSweepTimer = {
    expr = [
      hm.systemd.user.timers.cargo-sweep.Timer.OnCalendar
      hm.systemd.user.timers.cargo-sweep.Timer.Persistent
      hm.systemd.user.timers.cargo-sweep.Install.WantedBy
    ];
    expected = [
      "Sun 11:00"
      true
      [ "timers.target" ]
    ];
  };
  testCargoSweepService =
    let
      svc = hm.systemd.user.services.cargo-sweep.Service;
    in
    {
      expr = [
        svc.Type
        (map (c: lib.last (lib.splitString "/" c)) svc.ExecStart)
        svc.StandardOutput
        (lib.hasPrefix "PATH=/home/nwilliams-lucas/.cargo/bin:" (lib.head svc.Environment))
        (hm.home.activation ? cargoSweepLogDir)
      ];
      expected = [
        "oneshot"
        [
          "cargo-sweep-scheduled"
          "cargo-target-reap"
        ]
        "append:/home/nwilliams-lucas/.cache/cargo-sweep/systemd.out.log"
        true
        true
      ];
    };
  # Daily: the cargo target dirs of merged, idle worktrees (behaviour in tests/worktree-target-reap.sh).
  testWorktreeTargetReap =
    let
      svc = hm.systemd.user.services.worktree-target-reap.Service;
      timer = hm.systemd.user.timers.worktree-target-reap;
    in
    {
      expr = [
        svc.Type
        (map (c: lib.last (lib.splitString "/" c)) svc.ExecStart)
        svc.Nice
        svc.IOSchedulingClass
        svc.StandardOutput
        timer.Timer.OnCalendar
        timer.Timer.Persistent
        timer.Install.WantedBy
      ];
      expected = [
        "oneshot"
        [ "worktree-target-reap" ]
        19
        "idle"
        "append:/home/nwilliams-lucas/.cache/cargo-sweep/worktree-target-reap.out.log"
        "*-*-* 05:40"
        true
        [ "timers.target" ]
      ];
    };
  testStarshipVariable = {
    expr = hm.home.sessionVariables.STARSHIP_LOG;
    expected = "error";
  };
  # Removing the native mise leaves its shims pointing at a deleted binary.
  testMiseReshimOnActivation = {
    expr = lib.hasInfix "/bin/mise reshim" (hm.home.activation.miseReshim.data or "");
    expected = true;
  };
  # The host's history DB was migrated by the native atuin 18.23.0; an older
  # binary refuses it ("migration ... was previously applied but is missing").
  testAtuinReadsHostDb = {
    expr = lib.versionAtLeast hm.programs.atuin.package.version "18.23.0";
    expected = true;
  };
  testMisePins = {
    expr = lib.getAttrs [
      "node"
      "pnpm"
      "bun"
      "terraform"
      "terraform-ls"
      "packer"
    ] hm.programs.mise.globalConfig.tools;
    expected = {
      node = "26.10.0";
      pnpm = "12.8.1";
      bun = "1.4.2";
      terraform = "1.16.4";
      terraform-ls = "0.39.0";
      packer = "1.16.1";
    };
  };
  # Sync is on: every host must run the same atuin.
  testAtuinSameOnMacs = {
    expr =
      flake.darwinConfigurations.nwl-mstudio.config.home-manager.users.nwilliams-lucas.programs.atuin.package.version;
    expected = hm.programs.atuin.package.version;
  };
}
