# system-manager OS layer for Linux agent hosts.
{ flake, lib }:
let
  smc = flake.systemConfigs.ai-agent-host;
  sm = smc.config;
  execLog = import ./lib/linux-exec-log.nix flake {
    enable = true;
    endpoint = "http://otlp.example.invalid:4317";
  };
in
{
  testSystemConfigEvaluates = {
    expr = lib.hasSuffix ".drv" smc.drvPath;
    expected = true;
  };
  # The Nix installer creates /etc/nix/nix.conf; take it over explicitly.
  testNixConfReplacesInstallerFile = {
    expr = sm.environment.etc."nix/nix.conf".replaceExisting;
    expected = true;
  };
  # Sorted (order is irrelevant to Nix) but not deduplicated, so a repeated
  # entry still fails.
  testTrustedUsers = {
    expr = lib.sort lib.lessThan sm.nix.settings.trusted-users;
    expected = [
      "nwilliams-lucas"
      "root"
    ];
  };
  # No other account of the host gets the Nix daemon; without the setting Nix allows everybody ("*").
  testAllowedUsers = {
    expr = sm.nix.settings.allowed-users;
    expected = [ "nwilliams-lucas" ];
  };
  # Replacing the installer's nix.conf must keep its build-users-group.
  testBuildUsersGroup = {
    expr = sm.nix.settings.build-users-group;
    expected = "nixbld";
  };
  testGithubTokenInclude = {
    expr = lib.hasInfix "!include /etc/nix/github-token.conf" sm.nix.extraOptions;
    expected = true;
  };
  testLinger = {
    expr = builtins.elem "f /var/lib/systemd/linger/nwilliams-lucas 0644 root root -" sm.systemd.tmpfiles.rules;
    expected = true;
  };
  testSshdDropIn = {
    expr = sm.environment.etc."ssh/sshd_config.d/05-nix-hardening.conf".text;
    expected = ''
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      PermitRootLogin no
      PubkeyAuthentication yes
    '';
  };
  testWeeklyGc = {
    expr = lib.toList sm.systemd.services.nix-gc.startAt;
    expected = [ "Sun *-*-* 03:00:00" ];
  };
  testPinnedCliPackages = {
    expr = builtins.attrNames flake.packages.x86_64-linux;
    expected = [
      "home-manager"
      "system-manager"
    ];
  };
  # Ubuntu owns /etc/passwd and /etc/group; system-manager's userborn would
  # rewrite them (e.g. root's shell to a Nix-store path). Never enable it.
  testUserbornDisabled = {
    expr = [
      sm.services.userborn.enable
      (sm.systemd.services ? userborn && sm.systemd.services.userborn.enable)
    ];
    expected = [
      false
      false
    ];
  };
  # Nothing may order on or pull in userborn.service: an ordering edge alone loads a not-found stub that the
  # activation engine then tries to restart, logging an error on every switch (olympus-sdk#860).
  testNoUnitReferencesUserborn = {
    expr = lib.filter (
      n:
      lib.any (d: lib.elem "userborn.service" (sm.systemd.services.${n}.${d} or [ ])) [
        "after"
        "before"
        "wants"
        "requires"
        "wantedBy"
        "requiredBy"
      ]
    ) (lib.attrNames sm.systemd.services);
    expected = [ ];
  };

  # The switch job (olympus-sdk#1736): never restarted by the switch it runs, never started by one.
  testSwitchJob = {
    expr = {
      inherit (sm.systemd.services.olympus-switch) restartIfChanged wantedBy;
      inherit (sm.systemd.services.olympus-switch.serviceConfig) Type;
      stopOnRemoval = sm.systemd.services.olympus-switch.unitConfig.X-StopOnRemoval;
      gate = lib.sort lib.lessThan (
        lib.filter (lib.hasPrefix "olympus/") (lib.attrNames sm.environment.etc)
      );
    };
    expected = {
      restartIfChanged = false;
      wantedBy = [ ];
      Type = "oneshot";
      stopOnRemoval = false;
      gate = [
        "olympus/root-gate"
        "olympus/root-unlock"
      ];
    };
  };

  # The exec record shipper (olympus-sdk#1656). ai-agent-host has it whenever the private input names a collector
  # (CI's stub does not). Behaviour: tests/atlas-exec-log-linux.sh.
  testExecLogOnWithCollector = {
    expr = sm.d.atlasExecLog.enable;
    expected = builtins.pathExists "${flake.inputs.olympus-sdk}/config/claude/telemetry.json";
  };
  testExecLogService = {
    expr = {
      inherit (execLog.systemd.services.olympus-exec-record.serviceConfig)
        DynamicUser
        SupplementaryGroups
        StateDirectoryMode
        ;
      onlyTheRecord = lib.filter (lib.hasInfix "matches ") (
        lib.splitString "\n" execLog.d.atlasExecLog.alloyConfig
      );
      failing = lib.filter (
        a: !a.assertion && lib.hasPrefix "d.atlasExecLog" a.message
      ) execLog.assertions;
    };
    expected = {
      DynamicUser = true;
      SupplementaryGroups = [ "systemd-journal" ];
      StateDirectoryMode = "0700";
      onlyTheRecord = [ "  matches        = \"SYSLOG_IDENTIFIER=atlas-exec\"" ];
      failing = [ ];
    };
  };
}
