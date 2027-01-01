# Server role (olympus-sdk #694, H20): mmini-01 as evaluated from the flake (d.server, system/darwin/server.nix and
# home/server.nix). Nothing is built. A personal Mac (nwl-mstudio) is the control: the same probes must find the
# workstation config there, so a probe that can never fire fails here instead of passing silently.
{ flake, lib }:
let
  user = "nwilliams-lucas";
  mini = flake.darwinConfigurations.mmini-01;
  sys = mini.config;
  hm = sys.home-manager.users.${user};
  ctl = flake.darwinConfigurations.nwl-mstudio.config;

  brews = c: map (b: b.name) c.homebrew.brews;
  casks = c: map (k: k.name) c.homebrew.casks;
  failing = c: map (a: a.message) (lib.filter (a: !a.assertion) c.assertions);
  with' = module: (mini.extendModules { modules = [ module ]; }).config;
  sudoers = c: c.environment.etc."sudoers.d/10-nix-darwin-extra-config".text or "";
  postActivation = c: c.system.activationScripts.postActivation.text;
in
{
  # The sudoers drop-in: one line, for the primary user only.
  testServerSudoers = {
    expr = lib.filter (lib.hasInfix "NOPASSWD") (lib.splitString "\n" (sudoers sys));
    expected = [ "${user} ALL=(ALL) NOPASSWD: ALL" ];
  };
  testServerSudoersControl = {
    expr = lib.hasInfix "NOPASSWD" (sudoers ctl);
    expected = false;
  };

  # atlas is the self-updating daemon in /usr/local/bin there: no Homebrew copy or its tap (the control keeps both).
  testServerNoBrewAtlas = {
    expr =
      map
        (c: [
          (lib.elem "nwlnexus/olympus/atlas" (brews c))
          (lib.hasInfix "nwlnexus/olympus" c.homebrew.extraConfig)
        ])
        [
          sys
          flake.darwinConfigurations.mmini-02.config
          flake.darwinConfigurations.data-hub.config
          ctl
        ];
    expected = [
      [
        false
        false
      ]
      [
        false
        false
      ]
      [
        false
        false
      ]
      [
        true
        true
      ]
    ];
  };

  # Touch ID for sudo is off on the server (the control keeps it).
  testServerNoTouchIdSudo = {
    expr = [
      sys.security.pam.services.sudo_local.touchIdAuth
      ctl.security.pam.services.sudo_local.touchIdAuth
    ];
    expected = [
      false
      true
    ];
  };

  # Tailscale: the Homebrew formula (never the app cask) run by the com.tailscale.tailscaled system daemon,
  # started at load and kept alive.
  testServerTailscaleFormula = {
    expr = [
      (lib.elem "tailscale" (brews sys))
      (lib.elem "tailscale-app" (casks sys))
    ];
    expected = [
      true
      false
    ];
  };
  testServerTailscaleDaemon = {
    expr =
      let
        d = sys.launchd.daemons.tailscaled.serviceConfig;
      in
      {
        inherit (d) Label RunAtLoad KeepAlive;
        execsFormula = lib.hasInfix "exec /opt/homebrew/bin/tailscaled" (lib.last d.ProgramArguments);
        plist = sys.launchd.daemons.tailscaled.serviceConfig.Label + ".plist";
      };
    expected = {
      Label = "com.tailscale.tailscaled";
      RunAtLoad = true;
      KeepAlive = true;
      execsFormula = true;
      plist = "com.tailscale.tailscaled.plist";
    };
  };
  testServerTailscaleDaemonControl = {
    expr = ctl.launchd.daemons ? tailscaled;
    expected = false;
  };

  # No GUI profile: base and dev only.
  testServerProfiles = {
    expr = lib.mapAttrs (_: p: p.enable) (
      lib.getAttrs [
        "base"
        "dev"
        "gui-small"
        "gui-full"
        "business"
      ] sys.d.profiles
    );
    expected = {
      base = true;
      dev = true;
      gui-small = false;
      gui-full = false;
      business = false;
    };
  };

  # No GUI casks from the always-on lists (iTerm2, Obsidian) and none of the GUI profile casks; the control has them.
  testServerNoGuiCasks = {
    expr =
      let
        gui = [
          "antigravity-cli"
          "iterm2"
          "obsidian"
          "sublime-text"
          "1password@beta"
        ];
      in
      {
        server = lib.filter (c: lib.elem c gui) (casks sys);
        control = lib.sort lib.lessThan (lib.filter (c: lib.elem c gui) (casks ctl));
      };
    expected = {
      server = [ ];
      control = [
        "1password@beta"
        "antigravity-cli"
        "iterm2"
        "obsidian"
        "sublime-text"
      ];
    };
  };

  # Power: never sleep, restart after a power failure or freeze, wake on LAN.
  testServerPower = {
    expr = {
      sleep = sys.power.sleep;
      inherit (sys.power) restartAfterPowerFailure restartAfterFreeze;
      wol = sys.networking.wakeOnLan.enable;
    };
    expected = {
      sleep = {
        computer = "never";
        display = "never";
        harddisk = "never";
        allowSleepByPowerButton = null;
      };
      restartAfterPowerFailure = true;
      restartAfterFreeze = true;
      wol = true;
    };
  };

  # pmset sets it too (systemsetup is silent without Full Disk Access). Remote Login goes through launchctl;
  # nothing in this role calls `systemsetup` itself (nix-darwin's own power step does, in its own script).
  testServerActivation = {
    expr =
      let
        t = postActivation sys;
      in
      [
        (lib.hasInfix "/usr/bin/pmset -a sleep 0 displaysleep 0 disksleep 0 autorestart 1 womp 1" t)
        (lib.hasInfix "launchctl enable system/com.openssh.sshd" t)
        (lib.hasInfix "launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist" t)
        (lib.hasInfix "systemsetup" t)
        (lib.hasInfix "pmset" (postActivation ctl))
      ];
    expected = [
      true
      true
      true
      false
      false
    ];
  };

  # No second-brain or agent-host layer; no 1Password app integration; no private input.
  testServerNothingPersonal = {
    expr = [
      (hm.d.agentHost.enable or false)
      hm.d.apps.onepassword.gui
      hm.d.claudeHarness.settings.autoModeFile
      hm.d.claudeHarness.telemetry.file
      sys.environment.etc."nix/inputs/olympus-sdk".enable
    ];
    expected = [
      false
      false
      null
      null
      false
    ];
  };

  # Nothing the role adds requires a GUI session: the only LaunchAgent is the dev profile's cargo-sweep (not added
  # by d.server), and there is no auto-login user.
  testServerNoLaunchAgents = {
    expr = [
      (lib.attrNames (lib.filterAttrs (_: a: a.enable) hm.launchd.agents))
      (sys.system.defaults.loginwindow.autoLoginUser or null)
    ];
    expected = [
      [ "cargo-sweep" ]
      null
    ];
  };

  # The host as shipped passes every assertion.
  testServerNoFailingAssertions = {
    expr = failing sys;
    expected = [ ];
  };

  # Each assertion fires.
  testServerAssertGuiProfiles = {
    expr = lib.sort lib.lessThan (
      failing (with' {
        d.profiles = {
          gui-small.enable = true;
          gui-full.enable = true;
          business.enable = true;
        };
      })
    );
    expected = [
      "d.server: business is a GUI profile; a server runs none."
      "d.server: gui-full is a GUI profile (the Claude Desktop app, the 1Password app); a server runs none."
      "d.server: gui-small is a GUI profile; a server runs none."
    ];
  };
  testServerAssertTailscaleApp = {
    expr = failing (with' {
      d.profiles.base.tailscale = lib.mkForce "app";
    });
    expected = [
      "d.server: Tailscale must be the Homebrew formula run as a system daemon (d.profiles.base.tailscale = \"formula\"), never the app."
    ];
  };
  testServerAssertSleep = {
    expr = failing (with' {
      power.sleep.computer = lib.mkForce 30;
    });
    expected = [ "d.server: the computer must never sleep (power.sleep.computer = \"never\")." ];
  };
  testServerAssertAutoLogin = {
    expr = failing (with' {
      system.defaults.loginwindow.autoLoginUser = "${user}";
    });
    expected = [ "d.server: no auto-login; every service is a LaunchDaemon." ];
  };

  # ---- d.server.ciRunner and d.server.linuxVm (olympus-sdk #694, H20) ----

  # Both modules evaluate with their defaults on mmini-01 and nothing is switched on for the control Mac.
  testRunnerVmOptions = {
    expr =
      let
        r = sys.d.server.ciRunner;
        v = sys.d.server.linuxVm;
      in
      {
        runner = {
          inherit (r)
            enable
            org
            group
            labels
            appIdFile
            installationIdFile
            privateKeyFile
            user
            workDir
            ;
        };
        vm = {
          inherit (v)
            enable
            name
            cpus
            memoryGiB
            diskGiB
            bridgeInterface
            image
            ;
        };
        control = [
          ctl.d.server.ciRunner.enable
          ctl.d.server.linuxVm.enable
          (ctl.launchd.daemons ? ci-runner)
          (ctl.launchd.daemons ? server-vm)
        ];
      };
    expected = {
      runner = {
        enable = true;
        org = "nwlnexus";
        group = "olympus-ci";
        labels = [
          "self-hosted"
          "macOS"
          "ARM64"
          "macos-arm64"
        ];
        appIdFile = "/var/root/ci-runner/app-id";
        installationIdFile = "/var/root/ci-runner/installation-id";
        privateKeyFile = "/var/root/ci-runner/private-key.pem";
        user = "_ghrunner";
        workDir = "/var/lib/ci-runner";
      };
      vm = {
        enable = true;
        name = "mmini-01-vm";
        cpus = 6;
        memoryGiB = 12;
        diskGiB = 150;
        bridgeInterface = "en0";
        image = "ghcr.io/cirruslabs/ubuntu:24.04";
      };
      control = [
        false
        false
        false
        false
      ];
    };
  };

  # The runner daemon: root (no UserName), kept alive, the credentials by path only, the runner pinned in the store.
  testRunnerDaemon = {
    expr =
      let
        d = sys.launchd.daemons.ci-runner.serviceConfig;
        e = d.EnvironmentVariables;
      in
      {
        inherit (d) Label RunAtLoad KeepAlive;
        root = (d.UserName or null) == null;
        argv = builtins.length d.ProgramArguments;
        # Waits for the /nix volume before exec'ing the store path (boot ordering).
        waitsForStore = lib.hasPrefix "/bin/wait4path /nix/store && exec /nix/store/" (
          lib.last d.ProgramArguments
        );
        user = e.CI_USER;
        labels = e.CI_LABELS;
        runnerPinned = lib.hasInfix "actions-runner-osx-arm64-" e.CI_RUNNER_DIR;
        keyPath = e.CI_PRIVATE_KEY_FILE;
        noSecretInEnv = !(lib.any (lib.hasInfix "BEGIN") (lib.attrValues e));
        maxIdle = e.CI_MAX_IDLE;
      };
    expected = {
      Label = "io.olympus.ci-runner";
      RunAtLoad = true;
      KeepAlive = true;
      root = true;
      argv = 3;
      waitsForStore = true;
      user = "_ghrunner";
      labels = "self-hosted,macOS,ARM64,macos-arm64";
      runnerPinned = true;
      keyPath = "/var/root/ci-runner/private-key.pem";
      noSecretInEnv = true;
      maxIdle = "21600";
    };
  };

  # Health heartbeat (olympus-sdk #392) on all three runner Macs: a root daemon every 60 s pushes to the tailnet OTLP
  # endpoint, the loop and the heartbeat share the state file outside workDir; the endpoint is per host; off removes
  # the daemon; the loop records wipe results and registrations; the payload carries the gauge names the cluster alerts
  # on. Sources are read, not built.
  testRunnerHeartbeat =
    let
      loopCode = builtins.readFile ../scripts/server/ci-runner-loop.sh;
      hbCode = builtins.readFile ../scripts/server/ci-runner-heartbeat.sh;
    in
    {
      expr = {
        hosts = lib.genAttrs [ "data-hub" "mmini-01" "mmini-02" ] (
          h:
          let
            c = flake.darwinConfigurations.${h}.config;
            d = c.launchd.daemons.ci-runner-heartbeat.serviceConfig;
            e = d.EnvironmentVariables;
          in
          {
            inherit (d) Label RunAtLoad StartInterval;
            root = (d.UserName or null) == null;
            waitsForStore = lib.hasPrefix "/bin/wait4path /nix/store && exec /nix/store/" (
              lib.last d.ProgramArguments
            );
            inherit (e) CI_HB_ENDPOINT CI_HB_LABEL CI_USER;
            sameState =
              e.CI_STATE_FILE == c.launchd.daemons.ci-runner.serviceConfig.EnvironmentVariables.CI_STATE_FILE;
            state = e.CI_STATE_FILE;
            stateDir = lib.hasInfix "/usr/bin/install -d -m 0700 -o root -g wheel /var/db/ci-runner" c.system.activationScripts.preActivation.text;
            newsyslog =
              lib.hasInfix "/var/log/ci-runner-heartbeat.log"
                c.environment.etc."newsyslog.d/ci-runner-heartbeat.conf".text;
          }
        );
        endpoint =
          (with' { d.server.ciRunner.heartbeat.endpoint = "http://collector.example:4318"; })
          .launchd.daemons.ci-runner-heartbeat.serviceConfig.EnvironmentVariables.CI_HB_ENDPOINT;
        off = (with' { d.server.ciRunner.heartbeat.enable = false; }).launchd.daemons ? ci-runner-heartbeat;
        loopRecords = map (s: lib.hasInfix s loopCode) [
          "state_set last_wipe_ok 0"
          "state_set last_wipe_ok 1"
          "state_set last_registration_timestamp"
        ];
        gauges = map (s: lib.hasInfix "\"${s}\"" hbCode) [
          "ci_runner_daemon_up"
          "ci_runner_runner_up"
          "ci_runner_last_registration_timestamp_seconds"
          "ci_runner_last_wipe_ok"
        ];
        resource = lib.hasInfix "\"service.name\"" hbCode && lib.hasInfix "\"host.name\"" hbCode;
      };
      expected = {
        hosts =
          let
            one = {
              Label = "io.olympus.ci-runner-heartbeat";
              RunAtLoad = true;
              StartInterval = 60;
              root = true;
              waitsForStore = true;
              CI_HB_ENDPOINT = "http://obs-otlp-ha.raptor-mimosa.ts.net:4318";
              CI_HB_LABEL = "io.olympus.ci-runner";
              CI_USER = "_ghrunner";
              sameState = true;
              state = "/var/db/ci-runner/state";
              stateDir = true;
              newsyslog = true;
            };
          in
          {
            data-hub = one;
            mmini-01 = one;
            mmini-02 = one;
          };
        endpoint = "http://collector.example:4318";
        off = false;
        loopRecords = [
          true
          true
          true
        ];
        gauges = [
          true
          true
          true
          true
        ];
        resource = true;
      };
    };

  # A state file inside workDir would be wiped with the runner user's files.
  testRunnerStateOutsideWorkDir = {
    expr = failing (with' {
      d.server.ciRunner.stateFile = "/var/lib/ci-runner/state";
    });
    expected = [ "d.server.ciRunner: stateFile must live outside workDir, which is wiped." ];
  };

  # The runner user: hidden, fixed id in the service range, no shell, not an admin, not in sudoers, no access to the
  # primary user's home.
  testRunnerUserUnprivileged = {
    expr =
      let
        u = sys.users.users._ghrunner;
        everyone = lib.concatStringsSep "\n" [
          (sudoers sys)
          (sys.environment.etc."sudoers".text or "")
        ];
        adminMembers = sys.users.groups.admin.members or [ ];
        wheelMembers = sys.users.groups.wheel.members or [ ];
      in
      {
        inherit (u) uid gid isHidden;
        shell = u.shell;
        known = [
          (lib.elem "_ghrunner" sys.users.knownUsers)
          (lib.elem "_ghrunner" sys.users.knownGroups)
        ];
        groupGid = sys.users.groups._ghrunner.gid;
        inSudoers = lib.hasInfix "_ghrunner" everyone;
        admin = lib.elem "_ghrunner" (adminMembers ++ wheelMembers);
        homeUnderPrimary = lib.hasPrefix "/Users/" u.home;
        home = u.home;
      };
    expected = {
      uid = 533;
      gid = 533;
      isHidden = true;
      shell = null;
      known = [
        true
        true
      ];
      groupGid = 533;
      inSudoers = false;
      admin = false;
      homeUnderPrimary = false;
      home = "/var/lib/ci-runner/home";
    };
  };

  # The JIT config is passed in the environment only: the script names the variable, never the --jitconfig flag, and
  # the daemon's argv is just the script. The bearer tokens reach curl on stdin. Sources are read, not built.
  testRunnerJitNotOnArgv =
    let
      script = builtins.readFile ../scripts/server/ci-runner-loop.sh;
      code = lib.filter (l: !(lib.hasPrefix "#" (lib.trim l))) (lib.splitString "\n" script);
      codeText = lib.concatStringsSep "\n" code;
    in
    {
      expr = {
        envVar = lib.hasInfix "ACTIONS_RUNNER_INPUT_JITCONFIG=$jit" codeText;
        noFlag = !(lib.hasInfix "--jitconfig" codeText);
        noJitInArgv =
          !(lib.hasInfix "run.sh \"$jit\"" codeText) && !(lib.hasInfix "--jitconfig $jit" codeText);
        bearerOnStdin = lib.hasInfix "curl -K -" codeText || lib.hasInfix "-K - -X" codeText;
        noBearerArg = !(lib.hasInfix "-H \"Authorization" codeText);
        generatesJit = lib.hasInfix "/actions/runners/generate-jitconfig" codeText;
        rs256 = lib.hasInfix "openssl dgst -sha256 -sign" codeText;
        nice = lib.hasInfix "nice -n" codeText;
        wipes = lib.hasInfix "empty_dir \"$home\" || rc=1" codeText;
      };
      expected = {
        envVar = true;
        noFlag = true;
        noJitInArgv = true;
        bearerOnStdin = true;
        noBearerArg = true;
        generatesJit = true;
        rs256 = true;
        nice = true;
        wipes = true;
      };
    };

  # Per-job wipe hardening (olympus-sdk #394 F1a): every persistence path of the runner user is cleared between jobs,
  # and the loop registers no runner when the wipe or the pf check fails (fail closed).
  testRunnerWipeHardening =
    let
      script = builtins.readFile ../scripts/server/ci-runner-loop.sh;
      code = lib.filter (l: !(lib.hasPrefix "#" (lib.trim l))) (lib.splitString "\n" script);
      codeText = lib.concatStringsSep "\n" code;
      has = s: lib.hasInfix s codeText;
    in
    {
      expr = {
        bootoutUser = has "launchctl bootout \"user/$uid\"";
        bootoutGui = has "launchctl bootout \"gui/$uid\"";
        killsAndChecks = has "pkill -KILL -U \"$uid\"" && has "pgrep -U \"$uid\"";
        crontab = has "crontab -u \"$CI_USER\" -r";
        atJobs = has "/usr/lib/cron/jobs/";
        denyChecked = has "for d in cron.deny at.deny; do";
        darwinDirs = map has [
          "DARWIN_USER_DIR"
          "DARWIN_USER_CACHE_DIR"
          "DARWIN_USER_TEMP_DIR"
        ];
        libraryNotSpared = !(has "! -name Library");
        foreignLaunchd = has "foreign_launchd_services \"$uid\"";
        failClosedWipe = has "if ! wipe; then";
        failClosedPf = has "if ! ensure_pf; then";
        pfVerifies = has "grep -q \"user = $uid\"";
        dnsFromResolvConf = has "-t ci_dns -T add $ns";
        lan6Filled = has "-t ci_lan6 -T add $lan6";
        keepsAppleRuleset = has "pfctl -q -f /etc/pf.conf" && !(has "pfctl -F all");
        # Idle recycle (olympus-sdk#1275): never a runner with a job (local Runner.Worker, GitHub's busy flag), and
        # only after the deregistration succeeded are the runner user's processes stopped.
        recycleIdleOnly =
          has "job_running \"$uid\" && return 1"
          && has "jq -r '.busy | tostring'"
          && has "[ \"$busy\" = false ] || return 1";
        contactsPlaceholder = has "placeholder_ok \"$p\"";
        # Registration comes after both checks.
        order =
          let
            before =
              a: b:
              lib.stringLength (lib.head (lib.splitString a codeText))
              < lib.stringLength (lib.head (lib.splitString b codeText));
          in
          before "if ! wipe; then" "jit=$(get_jit_config)"
          && before "if ! ensure_pf; then" "jit=$(get_jit_config)";
      };
      expected = {
        bootoutUser = true;
        bootoutGui = true;
        killsAndChecks = true;
        crontab = true;
        atJobs = true;
        denyChecked = true;
        darwinDirs = [
          true
          true
          true
        ];
        libraryNotSpared = true;
        foreignLaunchd = true;
        failClosedWipe = true;
        failClosedPf = true;
        pfVerifies = true;
        dnsFromResolvConf = true;
        lan6Filled = true;
        keepsAppleRuleset = true;
        recycleIdleOnly = true;
        contactsPlaceholder = true;
        order = true;
      };
    };

  # Network isolation (olympus-sdk #394 F4) on all three runner Macs: the loop gets the anchor and the rules; the rules
  # pass DNS to the host's resolvers only (a table the loop fills from /etc/resolv.conf), then block loopback below the ephemeral range, the private, CGNAT/tailnet,
  # link-local and multicast IPv4 ranges and all IPv6 but ::1, for the runner user only.
  testRunnerNetworkIsolation = {
    expr = lib.genAttrs [ "data-hub" "mmini-01" "mmini-02" ] (
      h:
      let
        c = flake.darwinConfigurations.${h}.config;
        e = c.launchd.daemons.ci-runner.serviceConfig.EnvironmentVariables;
        lines = lib.filter (l: l != "" && !(lib.hasPrefix "#" l)) (
          lib.splitString "\n" c.d.server.ciRunner.networkIsolation.rules
        );
      in
      {
        anchor = e.CI_PF_ANCHOR;
        rulesInStore = lib.hasSuffix "-ci-runner.pf.conf" e.CI_PF_RULES;
        log = e.CI_LOG_FILE;
        allForRunner = lib.all (lib.hasSuffix "user _ghrunner") (
          map (l: lib.removeSuffix " keep state" l) (lib.filter (l: !(lib.hasPrefix "table " l)) lines)
        );
        inherit lines;
      }
    );
    expected =
      let
        one = {
          anchor = "com.apple/400.olympus-ci-runner";
          rulesInStore = true;
          log = "/var/log/ci-runner.log";
          allForRunner = true;
          lines = [
            "table <ci_dns> persist"
            "pass out quick proto { udp tcp } from any to <ci_dns> port 53 user _ghrunner keep state"
            "block return out quick on lo0 proto { tcp udp } from any to any port < 49152 user _ghrunner"
            "block return out quick inet proto { tcp udp } from any to { 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 255.255.255.255 } user _ghrunner"
            "table <ci_lan6> persist"
            "block return out quick inet6 proto { tcp udp } from any to <ci_lan6> user _ghrunner"
            "block return out quick inet6 proto { tcp udp } from any to { fc00::/7 fe80::/10 ff00::/8 } user _ghrunner"
          ];
        };
      in
      {
        data-hub = one;
        mmini-01 = one;
        mmini-02 = one;
      };
  };

  # Who may use the Nix daemon: root and the primary user on every runner Mac; the default (everyone) without a runner.
  testRunnerNixDaemonUsers = {
    expr = {
      runners = lib.genAttrs (lib.attrNames (
        lib.filterAttrs (_: h: h.config.d.server.ciRunner.enable) flake.darwinConfigurations
      )) (h: lib.sort lib.lessThan flake.darwinConfigurations.${h}.config.nix.settings.allowed-users);
      without = (with' { d.server.ciRunner.enable = lib.mkForce false; }).nix.settings.allowed-users;
    };
    expected = {
      runners = lib.genAttrs [ "data-hub" "mmini-01" "mmini-02" ] (_: [
        user
        "root"
      ]);
      without = [ "*" ];
    };
  };

  # Per host: isolation off empties CI_PF_RULES (the loop then flushes the anchor); an exception and IPv6 ranges are
  # rendered as narrow rules.
  testRunnerNetworkIsolationOptions = {
    expr = {
      off =
        (with' { d.server.ciRunner.networkIsolation.enable = false; })
        .launchd.daemons.ci-runner.serviceConfig.EnvironmentVariables.CI_PF_RULES;
      exception =
        let
          c = with' {
            d.server.ciRunner.networkIsolation = {
              allowedDestinations = [
                {
                  address = "100.101.102.103";
                  port = 443;
                }
              ];
              blockIPv6 = false;
            };
          };
        in
        lib.filter (l: lib.hasInfix "100.101.102.103" l || lib.hasInfix "inet6" l) (
          lib.splitString "\n" c.d.server.ciRunner.networkIsolation.rules
        );
      allV6 = lib.filter (lib.hasInfix "inet6") (
        lib.splitString "\n"
          (with' { d.server.ciRunner.networkIsolation.blockIPv6 = true; })
          .d.server.ciRunner.networkIsolation.rules
      );
    };
    expected = {
      off = "";
      exception = [
        "pass out quick proto tcp from any to 100.101.102.103 port 443 user _ghrunner keep state"
        "block return out quick inet6 proto { tcp udp } from any to <ci_lan6> user _ghrunner"
        "block return out quick inet6 proto { tcp udp } from any to { fc00::/7 fe80::/10 ff00::/8 } user _ghrunner"
      ];
      allV6 = [
        "pass out quick on lo0 inet6 proto { tcp udp } from any to ::1 user _ghrunner keep state"
        "block return out quick inet6 proto { tcp udp } from any to any user _ghrunner"
      ];
    };
  };

  # Activation (#394 F1a, F13): the log is created root 0600 before the daemon loads; cron and at deny the runner
  # user; a direct Public-folder share group membership is removed.
  testRunnerActivationHardening = {
    expr =
      let
        pre = sys.system.activationScripts.preActivation.text;
        post = postActivation sys;
      in
      {
        logMode = lib.hasInfix "/bin/chmod 0600 /var/log/ci-runner.log" pre;
        logOwner = lib.hasInfix "/usr/sbin/chown root:wheel /var/log/ci-runner.log" pre;
        cronDeny = lib.hasInfix "/usr/lib/cron/cron.deny /usr/lib/cron/at.deny" post;
        noCronAllow = !(lib.hasInfix "cron.allow" post);
        sharepoint = lib.hasInfix "dseditgroup -o edit -d _ghrunner -t user" post;
        control = lib.hasInfix "cron.deny" (postActivation ctl);
      };
    expected = {
      logMode = true;
      logOwner = true;
      cronDeny = true;
      noCronAllow = true;
      sharepoint = true;
      control = false;
    };
  };

  # Runner group and labels per host (#394 F1b prep): the three Macs keep the shared group and labels; a host can
  # register in another group with its own label, and the loop gets both.
  testRunnerGroupLabels = {
    expr = {
      hosts = lib.genAttrs [ "data-hub" "mmini-01" "mmini-02" ] (
        h:
        let
          e =
            flake.darwinConfigurations.${h}.config.launchd.daemons.ci-runner.serviceConfig.EnvironmentVariables;
        in
        {
          inherit (e) CI_GROUP CI_LABELS;
        }
      );
      release =
        let
          e =
            (with' {
              d.server.ciRunner = {
                group = "olympus-release";
                labels = [
                  "self-hosted"
                  "macOS"
                  "ARM64"
                  "macos-release"
                ];
              };
            }).launchd.daemons.ci-runner.serviceConfig.EnvironmentVariables;
        in
        {
          inherit (e) CI_GROUP CI_LABELS;
        };
    };
    expected =
      let
        shared = {
          CI_GROUP = "olympus-ci";
          CI_LABELS = "self-hosted,macOS,ARM64,macos-arm64";
        };
      in
      {
        hosts = {
          data-hub = {
            CI_GROUP = "olympus-release";
            CI_LABELS = "self-hosted,macOS,ARM64,macos-release";
          };
          mmini-01 = shared;
          mmini-02 = shared;
        };
        release = {
          CI_GROUP = "olympus-release";
          CI_LABELS = "self-hosted,macOS,ARM64,macos-release";
        };
      };
  };

  # The Tart daemon: runs as the primary user, headless on the bridged NIC, KeepAlive, logs in the owner's
  # ~/Library/Logs, which needs no activation run (olympus-sdk#1261).
  testVmDaemon = {
    expr =
      let
        d = sys.launchd.daemons.server-vm.serviceConfig;
        e = d.EnvironmentVariables;
        runScript = builtins.readFile ../scripts/server/vm-run.sh;
      in
      {
        inherit (d)
          Label
          UserName
          RunAtLoad
          KeepAlive
          StandardOutPath
          ;
        name = e.VM_NAME;
        bridge = e.VM_BRIDGE;
        tart = lib.hasSuffix "/bin/tart" e.TART_BIN && lib.hasInfix "-tart-" e.TART_BIN;
        marker = e.VM_MARKER;
        runs = lib.hasInfix "exec \"$TART_BIN\" run --no-graphics \"--net-bridged=$VM_BRIDGE\" \"$VM_NAME\"" runScript;
        logNotFromActivation = !(lib.hasInfix "server-vm.log" (postActivation sys));
      };
    expected = {
      Label = "io.olympus.server-vm";
      UserName = user;
      RunAtLoad = true;
      KeepAlive = true;
      StandardOutPath = "/Users/${user}/Library/Logs/server-vm.log";
      name = "mmini-01-vm";
      bridge = "en0";
      tart = true;
      marker = "/Users/${user}/.tart/mmini-01-vm.provisioned";
      runs = true;
      logNotFromActivation = true;
    };
  };

  # Tart from nixpkgs (the cirruslabs tap no longer loads); the provisioning command is installed, not run on a switch.
  testVmTartAndProvision = {
    expr = {
      brew = lib.elem "cirruslabs/cli/tart" (brews sys);
      tart = lib.any (p: lib.getName p == "tart") sys.environment.systemPackages;
      command = lib.any (p: lib.getName p == "server-vm-provision") sys.environment.systemPackages;
      notInActivation = !(lib.hasInfix "server-vm-provision" (postActivation sys));
      controlHasNoTart = !(lib.elem "cirruslabs/cli/tart" (brews ctl));
    };
    expected = {
      brew = false;
      tart = true;
      command = true;
      notInActivation = true;
      controlHasNoTart = true;
    };
  };

  # The provisioning script hardens the image before the marker is written, and does not bridge the NIC itself.
  testVmProvisionHardens =
    let
      s = builtins.readFile ../scripts/server/vm-provision.sh;
    in
    {
      expr = map (lib.flip lib.hasInfix s) [
        "PasswordAuthentication no"
        "install.sh --host --name $VM_NAME"
        "passwd -l admin"
        "--random-mac"
        "admin password login is refused"
        "dhcp-identifier=mac"
      ];
      expected = [
        true
        true
        true
        true
        true
        true
      ];
    };
  # atlas and Tailscale SSH are the ways in: no account and no sudo rule is made, and the default login is locked only
  # after the VM is in the tailnet.
  testVmProvisionMakesNoAccount =
    let
      s = builtins.readFile ../scripts/server/vm-provision.sh;
      before = builtins.head (lib.splitString "passwd -l admin" s);
    in
    {
      expr = {
        account = lib.any (lib.flip lib.hasInfix s) [
          "useradd"
          "NOPASSWD"
          "ansible"
        ];
        tailnetFirst = lib.hasInfix "tailscale status" before;
      };
      expected = {
        account = false;
        tailnetFirst = true;
      };
    };
  testVmProvisionNeverBridges = {
    expr = lib.hasInfix "net-bridged" (builtins.readFile ../scripts/server/vm-provision.sh);
    expected = false;
  };

  # Without d.server the modules refuse to switch on (the control Mac is a workstation).
  testRunnerVmAssertWithoutServer = {
    expr = lib.sort lib.lessThan (
      failing
        (flake.darwinConfigurations.nwl-mstudio.extendModules {
          modules = [
            {
              d.server.ciRunner.enable = true;
              d.server.linuxVm.enable = true;
            }
          ];
        }).config
    );
    expected = [
      "d.server.ciRunner needs d.server.enable: the runner is part of the server role."
      "d.server.linuxVm needs d.server.enable: the VM is part of the server role."
    ];
  };
  testRunnerAssertUser = {
    expr = failing (with' {
      d.server.ciRunner.user = lib.mkForce user;
    });
    expected = [
      "d.server.ciRunner.user must be a dedicated unprivileged user, not root or the primary user."
    ];
  };
  testRunnerAssertCredentialsOutsideWorkDir = {
    expr = failing (with' {
      d.server.ciRunner.privateKeyFile = "/var/lib/ci-runner/key.pem";
    });
    expected = [
      "d.server.ciRunner: the credential files must live outside workDir, which is wiped and owned by the runner user."
    ];
  };

  # data-hub (olympus-sdk #701): compute like the minis, with a larger VM; Tailscale stays Ansible's, Postgres is gone.
  testDataHubCompute = {
    expr =
      let
        dh = flake.darwinConfigurations.data-hub.config;
      in
      {
        inherit (dh.d.server) tailscaleDaemon;
        runner = dh.d.server.ciRunner.enable;
        vm = {
          inherit (dh.d.server.linuxVm)
            enable
            name
            cpus
            memoryGiB
            ;
        };
        daemons = map (n: dh.launchd.daemons ? ${n}) [
          "ci-runner"
          "server-vm"
          "tailscaled"
        ];
        postgres = lib.elem "postgresql@16" (brews dh);
        failing = failing dh;
      };
    expected = {
      tailscaleDaemon = false;
      runner = true;
      vm = {
        enable = true;
        name = "data-hub-vm";
        cpus = 8;
        memoryGiB = 32;
      };
      daemons = [
        true
        true
        false
      ];
      postgres = false;
      failing = [ ];
    };
  };
}
