# Per-account agent tooling on Linux agent hosts.
{ flake, lib }:
let
  hm = flake.homeConfigurations."nwilliams-lucas@ai-agent-host".config;
  svc = hm.systemd.user.services;
  h = "/home/nwilliams-lucas";
  pkgNames = map lib.getName hm.home.packages;
  # home-manager normalizes unit values to lists; read either form as one string.
  str = v: lib.concatStringsSep " " (map toString (lib.toList v));
in
{
  # The marker file that turns on the sudo-guard hook, with the host's own route to root work in it.
  testSudoGuard = {
    expr = lib.hasInfix "goes through atlas" hm.xdg.configFile."agent-harness/sudo-guard".text;
    expected = true;
  };
  testHostRootCommands = {
    expr = lib.sort lib.lessThan (
      lib.filter (
        n:
        lib.elem n [
          "host-switch"
          "root-run"
          "root-unlock"
        ]
      ) (map lib.getName hm.home.packages)
    );
    expected = [
      "host-switch"
      "root-run"
      "root-unlock"
    ];
  };
  testRemoteControlUnits = {
    expr = lib.sort lib.lessThan (lib.attrNames (lib.filterAttrs (n: _: lib.hasInfix "-rc-" n) svc));
    expected = [
      "claude-rc-personal"
      "codex-rc-personal"
    ];
  };
  testClaudeWorkingDirectory = {
    expr = (str svc.claude-rc-personal.Service.WorkingDirectory);
    expected = "${h}/projects/personal";
  };
  testClaudeServerMode = {
    expr = lib.hasSuffix "/bin/claude-personal remote-control" (
      str svc.claude-rc-personal.Service.ExecStart
    );
    expected = true;
  };
  # Codex 0.159's foreground `remote-control` fails its socket-parent check;
  # the managed daemon (`start`/`stop`) works, so the unit drives that.
  testCodexDaemonManaged = {
    expr =
      let
        u = svc.codex-rc-personal.Service;
      in
      [
        (u.Type or null)
        (u.RemainAfterExit or false)
        (lib.hasSuffix "/bin/codex-personal remote-control start" (str (u.ExecStart or "")))
        (lib.hasSuffix "/bin/codex-personal remote-control stop" (str (u.ExecStop or "")))
        (u.Restart or null)
      ];
    expected = [
      "oneshot"
      true
      true
      true
      "on-failure"
    ];
  };
  testClaudeCondition = {
    expr = lib.hasSuffix "/bin/test -f ${h}/.claude-personal/.credentials.json" (
      str svc.claude-rc-personal.Service.ExecCondition
    );
    expected = true;
  };
  testCodexCondition = {
    expr = lib.hasSuffix "/bin/test -f ${h}/.codex-personal/auth.json" (
      str svc.codex-rc-personal.Service.ExecCondition
    );
    expected = true;
  };
  testRestartAndBoot = {
    expr = [
      (str svc.claude-rc-personal.Service.Restart)
      svc.claude-rc-personal.Install.WantedBy
    ];
    expected = [
      "always"
      [ "default.target" ]
    ];
  };
  testDefaultAccount = {
    expr = [
      hm.home.sessionVariables.CLAUDE_CONFIG_DIR
      hm.home.sessionVariables.CODEX_HOME
    ];
    expected = [
      "${h}/.claude-personal"
      "${h}/.codex-personal"
    ];
  };
  # The account follows $PWD at every prompt (after direnv), so nested repos
  # with their own .envrc keep the right account.
  testAccountPromptHook = {
    expr = map (x: lib.hasInfix x hm.programs.zsh.initContent) [
      "precmd_functions+=(_agent_host_account)"
      "${h}/projects/work/*) export CLAUDE_CONFIG_DIR=${h}/.claude-work CODEX_HOME=${h}/.codex-work ;;"
      "${h}/projects/personal/*) export CLAUDE_CONFIG_DIR=${h}/.claude-personal CODEX_HOME=${h}/.codex-personal ;;"
      "*) export CLAUDE_CONFIG_DIR=${h}/.claude-personal CODEX_HOME=${h}/.codex-personal ;;"
    ];
    expected = [
      true
      false
      true
      true
    ];
  };
  # The tree-level .envrc no longer carries the account (nearest-.envrc-only).
  testDirenvHooksCarryNoAccount = {
    expr = lib.hasInfix "CLAUDE_CONFIG_DIR" hm.home.file."direnv-hook-personal".text;
    expected = false;
  };
  # Second-brain wiki (olympus-sdk #562): a checkout path outside both project trees, set for every session,
  # an activation clone, and an hourly pull timer that can only fast-forward.
  testSecondBrainPath = {
    expr = hm.home.sessionVariables.SECOND_BRAIN_PATH;
    expected = "${h}/.local/share/second-brain";
  };
  testSecondBrainClone = {
    expr = lib.hasSuffix "second-brain-sync clone || true" (
      lib.removeSuffix "\n" hm.home.activation.secondBrainClone.data
    );
    expected = true;
  };
  testSecondBrainTimer = {
    expr =
      let
        t = hm.systemd.user.timers.second-brain-pull;
      in
      [
        (str t.Timer.OnCalendar)
        t.Timer.Persistent
        t.Install.WantedBy
        (lib.hasSuffix "/bin/second-brain-sync pull" (str svc.second-brain-pull.Service.ExecStart))
        (lib.elem "SECOND_BRAIN_PATH=${h}/.local/share/second-brain" svc.second-brain-pull.Service.Environment)
      ];
    expected = [
      "hourly"
      true
      [ "timers.target" ]
      true
      true
    ];
  };
  testBrainCommandLinked = {
    expr = hm.home.file ? ".claude-personal/commands/brain.md";
    expected = true;
  };
  testCommands = {
    expr = map (n: builtins.elem n pkgNames) [
      "claude-personal"
      "claude-work"
      "codex-personal"
      "codex-work"
      "agents"
    ];
    expected = [
      true
      false
      true
      false
      true
    ];
  };
  # Codex refuses to start when CODEX_HOME doesn't exist ("that path does not exist").
  testConfigDirsCreated = {
    expr =
      map (d: lib.hasInfix "install -d -m 0700 ${h}/${d}" (hm.home.activation.agentHostDirs.data or ""))
        [
          ".claude-personal"
          ".claude-work"
          ".codex-personal"
          ".codex-work"
        ];
    expected = [
      true
      false
      true
      false
    ];
  };

  # Personal-only (olympus-sdk#693, home/personal-only.nix): ai-agent-host carries no work account, tree, secret,
  # git include or ssh block.
  testPersonalOnlyOn = {
    expr = [
      hm.d.personalOnly.enable
      hm.d.workOnly.enable
      hm.d.apps.onepassword.allowedAccounts
      hm.d.apps.onepassword.tokenFiles.work
    ];
    expected = [
      true
      false
      [ "my.1password.com" ]
      null
    ];
  };
  testPersonalOnlyNoWorkEnvrc = {
    expr = [
      hm.home.file."direnv-hook-work".enable
      hm.home.file."direnv-hook-personal".enable
      (lib.elem "${h}/projects/work/.envrc" (
        lib.mapAttrsToList (_: f: f.target) (lib.filterAttrs (_: f: f.enable) hm.home.file)
      ))
    ];
    expected = [
      false
      true
      false
    ];
  };
  testPersonalOnlyNoWorkSecrets = {
    expr =
      let
        secrets = hm.op-secrets.secrets;
        text = builtins.toJSON (lib.mapAttrs (_: s: removeAttrs s [ "template" ]) secrets);
      in
      [
        (hm.home.activation ? workEnvToken)
        (lib.hasInfix "dtlrinc" text)
        (lib.hasInfix "projects/work" text)
      ];
    expected = [
      false
      false
      false
    ];
  };
  testPersonalOnlyNoWorkAgents = {
    expr = [
      # "worktree" (worktree-target-reap) is not the work account.
      (lib.filter (n: lib.hasInfix "work" (lib.replaceStrings [ "worktree" ] [ "" ] n)) (
        lib.attrNames svc
      ))
      (lib.attrNames hm.d.agentHost.accounts)
      (lib.hasInfix "projects/work" hm.programs.zsh.initContent)
    ];
    expected = [
      [ ]
      [ "personal" ]
      false
    ];
  };
  testPersonalOnlyNoWorkGitSsh = {
    expr =
      let
        git = hm.xdg.configFile."git/config".text;
        ssh = hm.home.file.".ssh/config".text;
      in
      [
        (map (i: i.condition) hm.programs.git.includes)
        (lib.hasInfix "gitconfig-work" git)
        (lib.hasInfix "github.com-work" (git + ssh))
        (lib.hasInfix "gitlab-work.com" ssh)
        (lib.hasInfix "dtlronline" ssh)
        (lib.hasInfix "Host github.com\n" ssh)
      ];
    expected = [
      [ "gitdir:projects/personal/" ]
      false
      false
      false
      false
      true
    ];
  };

  # Other hosts are unchanged: personalOnly is off, the work tree and account are still there.
  testPersonalOnlyOffElsewhere = {
    expr =
      let
        mac = flake.darwinConfigurations.nwl-mstudio.config.home-manager.users.nwilliams-lucas;
        wk = flake.darwinConfigurations.dtlr-ai-agent-host.config.home-manager.users.nwilliams-lucas;
      in
      [
        mac.d.personalOnly.enable
        wk.d.personalOnly.enable
        mac.home.file."direnv-hook-work".enable
        (mac.home.activation ? workEnvToken)
        (map (i: i.condition) mac.programs.git.includes)
        (lib.hasInfix "Host github.com-work" mac.home.file.".ssh/config".text)
      ];
    expected = [
      false
      false
      true
      true
      [
        "gitdir:projects/work/"
        "hasconfig:remote.*.url:git@github.com-work/**"
        "hasconfig:remote.*.url:git@gitlab-work.com/**"
        "gitdir:projects/personal/"
      ]
      true
    ];
  };
  # The assertions (they abort evaluation of the activation package): none fails as deployed; mutually exclusive
  # with workOnly; no account rooted under the work tree; no work token file.
  testPersonalOnlyAssertions = {
    expr =
      let
        evaluates =
          mods:
          (builtins.tryEval (
            builtins.unsafeDiscardStringContext
              (flake.homeConfigurations."nwilliams-lucas@ai-agent-host".extendModules {
                modules = mods;
              }).config.home.activationPackage.drvPath
          )).success;
      in
      map evaluates [
        [ ]
        [ { d.workOnly.enable = true; } ]
        [ { d.agentHost.accounts.work.root = "${h}/projects/work"; } ]
        [ { d.apps.onepassword.tokenFiles.work = "${h}/.config/work/1penv"; } ]
      ];
    expected = [
      true
      false
      false
      false
    ];
  };
  # Nightly auto-memory to wiki-inbox proposals (olympus-sdk #669): a user timer, personal account only.
  testMemoryWikiSyncTimer = {
    expr =
      let
        t = hm.systemd.user.timers.memory-wiki-sync.Timer;
        u = hm.systemd.user.services.memory-wiki-sync.Service;
      in
      [
        t.OnCalendar
        t.Persistent
        (lib.hasSuffix "/bin/memory-wiki-sync-run" (str u.ExecStart))
        (lib.any (lib.hasPrefix "MEMORY_WIKI_SYNC_ACCOUNTS=personal") (lib.toList u.Environment))
      ];
    expected = [
      "*-*-* 03:30:00"
      true
      true
      true
    ];
  };
  # The memory jobs report each run (olympus-sdk#1728); the command they end with stays the job itself.
  testMemoryJobsReport = {
    expr = map (n: lib.hasInfix "-report-${n} " (str svc.${n}.Service.ExecStart)) [
      "memory-compile"
      "memory-wiki-sync"
    ];
    expected = [
      true
      true
    ];
  };
  testMemoryWikiSyncGuards = {
    expr =
      let
        evaluates =
          mods:
          (builtins.tryEval (
            builtins.unsafeDiscardStringContext
              (flake.homeConfigurations."nwilliams-lucas@ai-agent-host".extendModules {
                modules = mods;
              }).config.home.activationPackage.drvPath
          )).success;
      in
      map evaluates [
        [ { d.agentHost.memoryWikiSync.accounts = [ "personal" ]; } ]
        [ { d.agentHost.memoryWikiSync.accounts = [ "work" ]; } ]
        [
          {
            d.agentHost.secondBrain.enable = false;
            d.agentHost.memoryWikiSync.enable = true;
          }
        ]
      ];
    expected = [
      true
      false
      false
    ];
  };

  # Scheduled agent jobs (olympus-sdk#572/#573, home/agent-host/agent-jobs.nix): on for ai-agent-host, off by default.
  testAgentJobsOnHost = {
    expr =
      let
        t = hm.systemd.user.timers;
        s = hm.systemd.user.services;
      in
      [
        (str t.agent-readout.Timer.OnCalendar)
        t.agent-readout.Timer.Persistent
        (lib.hasSuffix "/scripts/agent-readout/readout.py --report" (str s.agent-readout.Service.ExecStart))
        (lib.hasInfix "CLAUDE_CONFIG_DIR=${h}/.claude-personal" (str s.agent-readout.Service.Environment))
        (str t.goal-runner.Timer.OnUnitInactiveSec)
        (str t.goal-runner.Timer.OnBootSec)
        (lib.hasSuffix "/scripts/goal-runner/goal_runner.py --timeout 14400" (
          str s.goal-runner.Service.ExecStart
        ))
        (str s.goal-runner.Service.WorkingDirectory)
        (str s.goal-runner.Service.KillMode)
        (str s.goal-runner.Service.TimeoutStartSec)
        (lib.hasInfix "${h}/.local/bin" (str s.goal-runner.Service.Environment))
        # gh needs GH_TOKEN from the account .env, like the claude-<acct> launchers.
        (lib.hasInfix "agent-job-env" (str s.agent-readout.Service.ExecStart))
        (lib.hasInfix "agent-job-env" (str s.goal-runner.Service.ExecStart))
        s.goal-runner.Service.SuccessExitStatus
      ];
    expected = [
      "Tue *-*-* 14:17:00 UTC"
      true
      true
      true
      "15min"
      "10min"
      true
      "${h}/projects/personal/olympus-sdk"
      "mixed"
      "5h"
      true
      true
      true
      3
    ];
  };
  # The daily check that sudo is closed to the agents (olympus-sdk#1736): on with hostRoot, daily, as this host's agent.
  testSudoCheck = {
    expr = [
      (str hm.systemd.user.timers.sudo-check.Timer.OnCalendar)
      (lib.hasSuffix "/bin/sudo-check" (str hm.systemd.user.services.sudo-check.Service.ExecStart))
      (str hm.systemd.user.services.sudo-check.Unit.ConditionPathExists)
    ];
    expected = [
      "*-*-* 12:30:00 UTC"
      true
      "${h}/.config/atlas/delegate.json"
    ];
  };
  # Managed agents (olympus-sdk#1691): one timer each, skipped until the agent is enrolled on the host.
  testManagedAgents = {
    expr =
      let
        t = hm.systemd.user.timers;
        s = hm.systemd.user.services;
      in
      [
        (lib.filter (lib.hasPrefix "managed-agent-") (lib.attrNames t))
        (str t.managed-agent-disk.Timer.OnCalendar)
        (str t.managed-agent-updates.Timer.OnCalendar)
        (lib.hasSuffix "/scripts/managed-agents/managed_agent.py disk" (
          str s.managed-agent-disk.Service.ExecStart
        ))
        (lib.hasInfix "agent-job-env" (str s.managed-agent-disk.Service.ExecStart))
        s.managed-agent-disk.Service.SuccessExitStatus
        (str s.managed-agent-updates.Unit.ConditionPathExists)
      ];
    expected = [
      [
        "managed-agent-disk"
        "managed-agent-updates"
      ]
      "*-*-* 13:00:00 UTC"
      "Fri *-*-* 14:00:00 UTC"
      true
      true
      3
      "${h}/.config/atlas-agents/updates/delegate.json"
    ];
  };
  testAgentJobsOffByDefault = {
    expr =
      let
        off =
          (flake.homeConfigurations."nwilliams-lucas@ai-agent-host".extendModules {
            modules = [
              {
                d.agentHost.jobs.readout.enable = lib.mkForce false;
                d.agentHost.jobs.goalRunner.enable = lib.mkForce false;
              }
            ];
          }).config;
      in
      map (n: off.systemd.user.timers ? ${n} || off.systemd.user.services ? ${n}) [
        "agent-readout"
        "goal-runner"
      ];
    expected = [
      false
      false
    ];
  };
  # Remote Control units are not touched by the jobs.
  testAgentJobsNoRcUnits = {
    expr = lib.sort lib.lessThan (
      lib.attrNames (lib.filterAttrs (n: _: lib.hasInfix "-rc-" n) hm.systemd.user.timers)
    );
    expected = [ ];
  };
  # Nightly knowledge compile (olympus-sdk#455): a timer, the personal account, its own clone.
  testMemoryCompileTimer = {
    expr = [
      (str hm.systemd.user.timers.memory-compile.Timer.OnCalendar)
      (lib.hasSuffix "/bin/memory-compile-run" (str svc.memory-compile.Service.ExecStart))
      (lib.elem "CLAUDE_CONFIG_DIR=${h}/.claude-personal" (
        lib.toList svc.memory-compile.Service.Environment
      ))
      (lib.elem "MEMORY_COMPILE_DIR=${h}/.local/state/memory-compile/second-brain" (
        lib.toList svc.memory-compile.Service.Environment
      ))
      (lib.elem "MEMORY_COMPILE_SECRETS_FILE=${h}/projects/personal/.env" (
        lib.toList svc.memory-compile.Service.Environment
      ))
    ];
    expected = [
      "*-*-* 04:45:00"
      true
      true
      true
      true
    ];
  };
  # Read-only kubectl through the Tailscale operator's API-server proxy (olympus-sdk#935): context compute-hub,
  # written only while ~/.kube/config holds no client key, no tailnet name in the store.
  testAgentsViewKubeconfig =
    let
      d = hm.home.activation.agentHostKubeconfig.data;
    in
    {
      expr = [
        (lib.hasInfix "grep -q 'client-key-data' \"$KCFG\"" d)
        (lib.hasInfix "set-cluster compute-hub --server=\"https://compute-hub-operator.$SUFFIX\"" d)
        (lib.hasInfix "set-credentials compute-hub --token=unused" d)
        (lib.hasInfix "use-context compute-hub" d)
        (lib.hasInfix ".ts.net" d)
      ];
      expected = [
        true
        true
        true
        true
        false
      ];
    };
  # Long-lived Claude token (setup-token) for headless runs only: its own 0600 file in the account dir, the
  # claude-token wrapper, the memory compile; never the tree .env the Remote Control service and shells read.
  testClaudeOauthToken = {
    expr =
      let
        sec = hm.op-secrets.secrets.claude-oauth-token-personal;
        mc = svc.memory-compile.Service.Environment;
      in
      [
        sec.type
        sec.source
        sec.account
        sec.dest
        sec.mode
        (sec.serviceAccountTokenCommand != null)
        hm.d.agentHost.claudeOauthTokenFiles
        (lib.elem "claude-token" pkgNames)
        (lib.hasInfix "CLAUDE_OAUTH_TOKEN_FILE=${h}/.claude-personal/oauth-token" (str mc))
        (lib.hasInfix "OAUTH" (builtins.readFile ../home/secrets/personal-env.tpl))
        (lib.hasInfix "OAUTH" (str svc.claude-rc-personal.Service.ExecStart))
      ];
    expected = [
      "field"
      "op://Dev/s6hlega2p2kpssabblaxqz52s4/credential"
      "my.1password.com"
      "${h}/.claude-personal/oauth-token"
      "0600"
      true
      { personal = "${h}/.claude-personal/oauth-token"; }
      true
      true
      false
      false
    ];
  };
}
