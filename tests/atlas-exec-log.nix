# The atlas exec record shipper (d.atlasExecLog, system/darwin/atlas-exec-log.nix; olympus-sdk#1457 WP7), evaluated from
# the flake: the module on data-hub with a test endpoint, and which hosts have it on. Nothing is built. What Alloy does
# with the config: tests/atlas-exec-log.sh. The Linux module: tests/system-manager.nix, tests/atlas-exec-log-linux.sh.
{ flake, lib }:
let
  mini = flake.darwinConfigurations.data-hub;
  with' = module: (mini.extendModules { modules = [ module ]; }).config;
  failing = c: map (a: a.message) (lib.filter (a: !a.assertion) c.assertions);
  on = with' {
    d.atlasExecLog = {
      enable = true;
      endpoint = lib.mkForce "http://otlp.example.invalid:4318";
    };
  };
  name = "_atlas_exec_log";
in
{
  # On for the hosts the owner chose and no other.
  testAtlasExecLogHosts = {
    expr = lib.attrNames (
      lib.filterAttrs (
        _: h:
        h.config.d.atlasExecLog.enable
        || h.config.launchd.daemons ? atlas-exec-log
        || h.config.users.groups ? ${name}
      ) flake.darwinConfigurations
    );
    expected = [
      "data-hub"
      "mmini-01"
      "mmini-02"
    ];
  };

  # The servers send to the runner heartbeat's collector and to nothing else.
  testAtlasExecLogDestination = {
    expr =
      map
        (
          h:
          with flake.darwinConfigurations.${h}.config.d;
          atlasExecLog.endpoint == server.ciRunner.heartbeat.endpoint
          && lib.length (lib.splitString "otelcol.exporter." atlasExecLog.alloyConfig) == 3
        )
        [
          "data-hub"
          "mmini-01"
          "mmini-02"
        ];
    expected = [
      true
      true
      true
    ];
  };

  # No destination, no build.
  testAtlasExecLogNeedsEndpoint = {
    expr = failing (with' {
      d.atlasExecLog.endpoint = lib.mkForce null;
    });
    expected = [
      "d.atlasExecLog.endpoint is required: there is no default destination for the exec record."
    ];
  };

  # The group the helper opens the record to: an id it accepts (200 or more), one account, no extra members, and that
  # account has no shell.
  testAtlasExecLogAccount = {
    expr = {
      failing = failing on;
      group = {
        inherit (on.users.groups.${name}) gid members;
      };
      user = {
        inherit (on.users.users.${name})
          uid
          gid
          isHidden
          createHome
          shell
          ;
      };
      alsoInGroup = lib.attrNames (
        lib.filterAttrs (n: u: n != name && u.gid == on.users.groups.${name}.gid) on.users.users
      );
      known = lib.elem name on.users.knownUsers && lib.elem name on.users.knownGroups;
    };
    expected = {
      failing = [ ];
      group = {
        gid = 534;
        members = [ ];
      };
      user = {
        uid = 534;
        gid = 534;
        isHidden = true;
        createHome = false;
        shell = null;
      };
      alsoInGroup = [ ];
      known = true;
    };
  };

  # Not root, own private state, no profiler or support bundle for local users.
  testAtlasExecLogDaemon = {
    expr =
      let
        d = on.launchd.daemons.atlas-exec-log.serviceConfig;
        cmd = lib.last d.ProgramArguments;
      in
      {
        inherit (d)
          UserName
          GroupName
          Umask
          KeepAlive
          ;
        flags = map (f: lib.hasInfix f cmd) [
          "/bin/wait4path /nix/store && exec "
          "--server.http.listen-addr=127.0.0.1:"
          "--server.http.enable-pprof=false"
          "--server.http.disable-support-bundle"
          "--disable-reporting"
        ];
        stateDir = lib.hasInfix "install -d -m 0700 -o 534 -g 534 /var/lib/atlas-exec-log " on.system.activationScripts.preActivation.text;
      };
    expected = {
      UserName = name;
      GroupName = name;
      Umask = 63;
      KeepAlive = true;
      flags = [
        true
        true
        true
        true
        true
      ];
      stateDir = true;
    };
  };

  # Only this record, by its exact names (the account cannot list the directory).
  testAtlasExecLogReadsOnlyTheRecord = {
    expr = lib.filter (lib.hasInfix "include  ") (lib.splitString "\n" on.d.atlasExecLog.alloyConfig);
    expected = [
      "  include           = [\"/var/lib/atlas-privileged/exec.log\", \"/var/lib/atlas-privileged/exec.log.1\"]"
    ];
  };
}
