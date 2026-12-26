# Root on an agent host once its sudo asks for a password (d.hostRoot; olympus-sdk#1736).
#
# - olympus-switch.service applies the merged main of this repository and nothing else (./switch-job.sh).
# - /etc/olympus/root-unlock opens root for 30 minutes, for when atlas or Hermes is down; /etc/olympus/root-gate runs
#   commands while it is open (./unlock.sh, ./gate.sh). Both log to the journal under the identifier olympus-root.
#
# This module changes no sudo rule: Ubuntu and the owner keep those. The owner's rule lets the user run, without a
# password, exactly `/usr/bin/systemctl start olympus-switch.service` and `/etc/olympus/root-gate`, never root-unlock.
# The commands for people and agents (host-switch, root-run, root-unlock) are in home/agent-host/host-root.nix.
{
  config,
  hostname,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.d.hostRoot;
  script =
    name: file: vars:
    pkgs.writeTextFile {
      inherit name;
      executable = true;
      text = ''
        #!${pkgs.runtimeShell}
        ${lib.toShellVars vars}
        export PATH
        ${builtins.readFile file}
      '';
      checkPhase = ''
        ${pkgs.stdenv.shellDryRun} "$target"
        ${lib.getExe pkgs.shellcheck-minimal} -e SC2154,SC2034 "$target"
      '';
    };
  # The commands run through the gate see this PATH too, so it holds Ubuntu's directories.
  gateVars = {
    STATE_DIR = "/run/olympus-root";
    UPTIME_FILE = "/proc/uptime";
    CGROUP_FILE = "/proc/self/cgroup";
    PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";
  };
in
{
  options.d.hostRoot = {
    enable = lib.mkEnableOption "the switch job for merged main and the 30-minute root unlock";
    repo = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9-]+/[A-Za-z0-9._-]+";
      default = "nwlnexus/nix-darwin-hm";
      description = "GitHub repository whose main branch the switch job applies.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.olympus-switch = {
      description = "Apply the merged main of ${cfg.repo} to this host";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      # A switch that changes or removes this unit must not restart or stop it: it is the one running.
      restartIfChanged = false;
      unitConfig.X-StopOnRemoval = false;
      environment.NIX_CONFIG = "extra-experimental-features = nix-command flakes";
      environment.HOME = "/root";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = script "olympus-switch" ./switch-job.sh {
          REPO = cfg.repo;
          HOST = hostname;
          PATH = "${
            lib.makeBinPath [
              config.nix.package
              pkgs.gitMinimal
            ]
          }:/usr/sbin:/usr/bin:/sbin:/bin";
        };
        RuntimeDirectory = "olympus-switch";
        RuntimeDirectoryPreserve = true;
        TimeoutStartSec = "1h";
      };
    };

    environment.etc."olympus/root-gate".source = script "root-gate" ./gate.sh gateVars;
    environment.etc."olympus/root-unlock".source = script "root-unlock" ./unlock.sh gateVars;
  };
}
