# Scheduled jobs of the agent harness that run scripts from the private olympus-sdk input (epic olympus-sdk#558).
# All are Linux systemd user timers on the one host that runs them (ai-agent-host); on macOS they are no-ops
# (nothing sets the options there).
#
#   readout     (#573)  weekly: `readout.py --report` sends the week to Olympus as a report of its own agent,
#                       enrolled by hand in ~/.config/atlas-agents/agent-readout (olympus-sdk#1728; the same week
#                       again changes nothing). Needs gh logged in, the tailnet Prometheus, the olympus-memory
#                       plugin's headersHelper and ~/.local/state/agent/denials.jsonl. It reads its settings from
#                       config/claude/telemetry.json next to the script (the default --config is repo-relative,
#                       so the store path works).
#   goalRunner  (#572)  every 15 minutes (counted from the end of the last pass): one pass over `agent:goal`
#                       issues. The script and its guard.py come from the store; the working directory is the
#                       olympus-sdk checkout. It reports its errors and one "alive" a day to Olympus once an
#                       agent is enrolled in ~/.config/atlas-agents/goal-runner (olympus-sdk#1728).
#   memoryReports (olympus-sdk#1728)  the memory compile and wiki sync timers report each run (job-report.nix).
#   managedAgents (olympus-sdk#1691)  one timer per managed agent (`managed-agent-<name>`): one pass of
#                       scripts/managed-agents/managed_agent.py as that agent's own identity, enrolled by hand in
#                       ~/.config/atlas-agents/<name>. Not enrolled yet: the unit is skipped. Each pass sends
#                       its report to Olympus. Pausing an agent is done in IRIS, not here.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.d.agentHost.jobs;
  inherit (pkgs.stdenv) isDarwin;
  home = config.home.homeDirectory;
  sdk = inputs.olympus-sdk;
  env = [
    "CLAUDE_CONFIG_DIR=${home}/.claude-${config.d.agentHost.defaultAccount}"
    "PATH=${config.d.agentHost.agentPath}"
  ];
  python = "${pkgs.python3}/bin/python3";
  acct = config.d.agentHost.defaultAccount;
  # Same environment as the claude-<acct> launchers (services.nix): the session vars, the account's .env and
  # GH_TOKEN from its GitHub token. A unit gets no login shell, so without this `gh` is logged out.
  # Unlike the launchers, a job also gets the account's long-lived Claude token (d.agentHost.accounts.<acct>
  # .claudeOauthToken) when one is configured: these runs are headless (no Remote Control, no claude.ai
  # connectors), and the token keeps them working when the /login session lapses. No token file: /login as before.
  tokenFile = config.d.agentHost.claudeOauthTokenFiles.${acct} or null;
  withAccountEnv = pkgs.writeShellScript "agent-job-env" ''
    sessionVars=${lib.escapeShellArg "${home}/.nix-profile/etc/profile.d/hm-session-vars.sh"}
    envFile=${lib.escapeShellArg "${config.d.agentHost.accounts.${acct}.root}/.env"}
    if [ -f "$sessionVars" ]; then . "$sessionVars"; fi
    if [ -f "$envFile" ]; then set -a; . "$envFile"; set +a; fi
    if [ -n "''${GITHUB_PERSONAL_ACCESS_TOKEN:-}" ]; then export GH_TOKEN="$GITHUB_PERSONAL_ACCESS_TOKEN"; fi
    export CLAUDE_CONFIG_DIR=${lib.escapeShellArg "${home}/.claude-${acct}"}
    ${lib.optionalString (tokenFile != null) ''
      tokenFile=${lib.escapeShellArg tokenFile}
      if [ -r "$tokenFile" ]; then
        CLAUDE_CODE_OAUTH_TOKEN="$(tr -d '[:space:]' < "$tokenFile")"
        export CLAUDE_CODE_OAUTH_TOKEN
      fi
    ''}
    exec "$@"
  '';
in
{
  options.d.agentHost.jobs = {
    readout.enable = lib.mkEnableOption "the weekly agent readout, sent to Olympus as a report (olympus-sdk#573, #1728)";
    goalRunner.enable = lib.mkEnableOption "the headless goal runner timer (olympus-sdk#572)";
    memoryReports.enable = lib.mkEnableOption "reports of the memory compile and wiki sync runs (olympus-sdk#1728)";
    managedAgents = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        disk = "*-*-* 13:00:00 UTC";
      };
      description = "Managed agents to run on this host: name (a pass of olympus-sdk scripts/managed-agents) to systemd OnCalendar.";
    };
  };

  config = lib.mkIf (config.d.agentHost.enable && !isDarwin) (
    lib.mkMerge [
      {
        systemd.user.services.agent-readout = lib.mkIf cfg.readout.enable {
          Unit.Description = "Weekly agent readout, as a report in Olympus";
          Service = {
            Type = "oneshot";
            Environment = env;
            ExecStart = "${withAccountEnv} ${python} ${sdk}/scripts/agent-readout/readout.py --report";
            TimeoutStartSec = "30min";
          };
        };
        systemd.user.timers.agent-readout = lib.mkIf cfg.readout.enable {
          Unit.Description = "Weekly agent readout (Tuesday, after the week closes)";
          Timer = {
            OnCalendar = "Tue *-*-* 14:17:00 UTC";
            Persistent = true;
          };
          Install.WantedBy = [ "timers.target" ];
        };

        systemd.user.services.goal-runner = lib.mkIf cfg.goalRunner.enable {
          Unit = {
            Description = "HW14 headless goal runner (one pass over agent:goal issues)";
            After = [ "network-online.target" ];
          };
          Service = {
            Type = "oneshot";
            Environment = env;
            WorkingDirectory = "${home}/projects/personal/olympus-sdk";
            ExecStart = "${withAccountEnv} ${python} ${sdk}/scripts/goal-runner/goal_runner.py --timeout 14400";
            # The runner exits 3 for a stuck goal (reported on the issue); only runner errors mark the unit failed.
            SuccessExitStatus = 3;
            # Must exceed --timeout plus the report; KillMode=mixed lets the runner stop its session cleanly.
            TimeoutStartSec = "5h";
            KillMode = "mixed";
            TimeoutStopSec = 150;
          };
        };
        systemd.user.timers.goal-runner = lib.mkIf cfg.goalRunner.enable {
          Unit.Description = "HW14 goal runner every 15 minutes";
          Timer = {
            OnBootSec = "10min";
            OnUnitInactiveSec = "15min";
            RandomizedDelaySec = 60;
          };
          Install.WantedBy = [ "timers.target" ];
        };
      }
      {
        systemd.user.services = lib.mapAttrs' (
          name: _:
          lib.nameValuePair "managed-agent-${name}" {
            Unit = {
              Description = "Managed agent ${name}: one pass over its hosts (olympus-sdk#1691)";
              After = [ "network-online.target" ];
              ConditionPathExists = "${home}/.config/atlas-agents/${name}/delegate.json";
            };
            Service = {
              Type = "oneshot";
              Environment = env;
              ExecStart = "${withAccountEnv} ${python} ${sdk}/scripts/managed-agents/managed_agent.py ${name}";
              # 3: the pass ran and its report names a problem; only runner errors mark the unit failed.
              SuccessExitStatus = 3;
              TimeoutStartSec = "6h";
            };
          }
        ) cfg.managedAgents;
        systemd.user.timers = lib.mapAttrs' (
          name: calendar:
          lib.nameValuePair "managed-agent-${name}" {
            Unit.Description = "Managed agent ${name} (olympus-sdk#1691)";
            Timer = {
              OnCalendar = calendar;
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          }
        ) cfg.managedAgents;
      }
    ]
  );
}
