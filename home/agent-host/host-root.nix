# The user's side of d.hostRoot (system/linux/host-root; olympus-sdk#1736): host-switch, root-run and root-unlock, and
# the daily check that sudo is closed to the agents.
{
  config,
  hostname,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.d.agentHost.hostRoot;
  # This host's own agent, the one its sessions use; the report needs its right "Allow reports" in IRIS.
  identity = "${config.home.homeDirectory}/.config/atlas";
  app =
    name: vars:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [
        pkgs.diffutils
        pkgs.gitMinimal
        pkgs.jq
        pkgs.python3
      ];
      text = lib.toShellVars vars + "\n" + builtins.readFile (./host-root + "/${name}.sh");
    };
in
{
  options.d.agentHost.hostRoot = {
    enable = lib.mkEnableOption "the commands host-switch, root-run and root-unlock (needs d.hostRoot in the host's os part)";
    repo = lib.mkOption {
      type = lib.types.str;
      default = "nwlnexus/nix-darwin-hm";
      description = "The same repository as d.hostRoot.repo.";
    };
  };

  config = lib.mkIf (config.d.agentHost.enable && cfg.enable) {
    home.packages = [
      (app "host-switch" {
        REPO = cfg.repo;
        HOST = hostname;
        REV_FILE = "/run/olympus-switch/rev";
      })
      (app "root-run" { })
      # Asks for the password: the owner's to type.
      (pkgs.writeShellScriptBin "root-unlock" ''exec sudo /etc/olympus/root-unlock "$@"'')
    ];

    systemd.user.services.sudo-check = {
      Unit = {
        Description = "Check that sudo is closed to the agents of this host (olympus-sdk#1736)";
        After = [ "network-online.target" ];
        ConditionPathExists = "${identity}/delegate.json";
      };
      Service = {
        Type = "oneshot";
        Environment = [ "PATH=${config.d.agentHost.agentPath}" ];
        ExecStart = lib.getExe (
          app "sudo-check" {
            SUDO = "/usr/bin/sudo";
            REPORTER = "${inputs.olympus-sdk}/scripts/reports/olympus_report.py";
            CONFIG_DIR = identity;
          }
        );
        TimeoutStartSec = "20min";
      };
    };
    systemd.user.timers.sudo-check = {
      Unit.Description = "Daily check that sudo is closed to the agents (olympus-sdk#1736)";
      Timer = {
        OnCalendar = "*-*-* 12:30:00 UTC";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
