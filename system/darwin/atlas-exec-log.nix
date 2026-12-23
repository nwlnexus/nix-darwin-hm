# Ship this Mac's atlas exec record to a log store (d.atlasExecLog; olympus-sdk#1457 WP7).
#
# The atlas root helper on macOS appends one JSON line per fleet command to /var/lib/atlas-privileged/exec.log. A
# file on the host is not evidence once the host's root is lost, so Grafana Alloy tails it and sends each line to an
# OTLP/HTTP logs receiver as it is written. This is the macOS side of what a journal reader does on Linux.
#
# Who can read the record is a boundary: a line can hold a full ad-hoc command.
# - The helper opens the file to the local group `_atlas_exec_log` and to nobody else, and only while that group
#   exists. This module makes the group, with one account in it (`_atlas_exec_log`, hidden, no shell, no home), whose
#   primary group it is. Never add a person or another service.
# - A member cannot list the directory, so both files are named exactly: no glob, polling only.
# - Alloy's read offsets and its send queue (which holds lines not yet accepted by the receiver) are in a 0700
#   directory of that account. Its HTTP server is on loopback with the profiler and the support bundle off: a heap
#   dump would show lines to any local user.
#
# Nothing is lost across a rotation (rename and create, at 8 MiB), a restart, or a receiver that is down: the receiver
# component identifies files by content, so it finishes exec.log.1 and never sends it twice, and offsets and queue are
# on disk. That needs Alloy's `public-preview` components (filelog, file storage). `loki.source.file`, the stable one,
# was tried first: when the rotation happened while Alloy was down it silently dropped every line written meanwhile,
# before and after the rotation. tests/atlas-exec-log.sh holds this module to it on every Alloy bump.
#
# The time of an entry in the store is the time Alloy read it, not the line's `ts`, so an entry that arrives late
# after Alloy was stopped still counts as new for an alert that looks at the last minutes. `ts` stays in the line.
#
# `endpoint` has no default: where these lines may go is the owner's decision per fleet.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.d.atlasExecLog;

  # The name the helper looks for (olympus-sdk packages/atlas-rs/privileged/src/host_record.rs, READER_GROUP). Its id
  # must be 200 or more, or the helper treats it as a shared system group and keeps the record root-only.
  account = "_atlas_exec_log";
  id = 534;
  record = "/var/lib/atlas-privileged/exec.log";
  stateDir = "/var/lib/atlas-exec-log";

  configFile = pkgs.writeText "atlas-exec-log.alloy" cfg.alloyConfig;

  # nixpkgs builds Alloy with Go's own resolver, which reads /etc/resolv.conf and nothing else. macOS keeps per-domain
  # resolvers (a tailnet's) elsewhere, so Alloy cannot find such a name ("no such host") while every other program on
  # the Mac can, and GODEBUG=netdns=cgo does not change it. So macOS looks the name up here, once per start, and Alloy
  # gets the address. No answer yet (boot): exit, and launchd tries again after ThrottleInterval. Only for http: with
  # https the name is needed for the certificate.
  start = pkgs.writeShellScript "atlas-exec-log-start" cfg.startScript;
in
{
  options.d.atlasExecLog = {
    enable = lib.mkEnableOption "shipping the atlas exec record (${record}) to an OTLP/HTTP logs receiver";
    endpoint = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "https?://[^\"[:space:]]+");
      default = null;
      example = "https://otlp.example.com:4318";
      description = ''
        Base URL of the OTLP/HTTP receiver; /v1/logs is appended. Required. The lines hold full commands: use a
        receiver that only takes data in, over an encrypted path.
      '';
    };
    alloyConfig = lib.mkOption {
      type = lib.types.lines;
      internal = true;
      readOnly = true;
      description = "The generated Alloy configuration (read-only; for tests and review).";
    };
    startScript = lib.mkOption {
      type = lib.types.lines;
      internal = true;
      readOnly = true;
      description = "What starts Alloy: resolves the endpoint's name, then runs its arguments (read-only; for tests and review).";
    };
  };

  config = lib.mkIf cfg.enable {
    d.atlasExecLog.startScript = ''
      endpoint=${lib.escapeShellArg (toString cfg.endpoint)}
      if [[ $endpoint =~ ^http://([A-Za-z0-9.-]*[A-Za-z][A-Za-z0-9.-]*)((:[0-9]+)?(/.*)?)$ ]]; then
        name=''${BASH_REMATCH[1]} rest=''${BASH_REMATCH[2]}
        found=$(''${ATLAS_EXEC_LOG_LOOKUP:-/usr/bin/dscacheutil} -q host -a name "$name")
        address=$(/usr/bin/awk '/^ip_address: /{print $2; exit}' <<<"$found")
        if [[ -z $address ]]; then
          address=$(/usr/bin/awk '/^ipv6_address: /{print "[" $2 "]"; exit}' <<<"$found")
        fi
        if [[ -z $address ]]; then
          echo "atlas-exec-log: cannot resolve $name yet" >&2
          exit 1
        fi
        endpoint=http://$address$rest
      fi
      export ATLAS_EXEC_LOG_ENDPOINT=$endpoint
      exec "$@"
    '';

    d.atlasExecLog.alloyConfig = ''
      // info: a failed delivery that will be retried is logged at this level and no other.
      logging {
        level = "info"
      }

      otelcol.storage.file "state" {
        directory = "${stateDir}/otelcol"
      }

      otelcol.receiver.filelog "atlas_exec" {
        include           = ["${record}", "${record}.1"]
        start_at          = "beginning"
        poll_interval     = "1s"
        include_file_name = false
        storage           = otelcol.storage.file.state.handler

        // service.name becomes the stream label service_name; the attributes become labels of each entry. Only root
        // can write the record, which is what uid says to the alert rules. The line itself is sent unchanged, also
        // when it does not parse.
        resource   = { "service.name" = "atlas-exec" }
        attributes = { uid = "0" }
        operators  = [
          { type = "json_parser", parse_to = "attributes.line", on_error = "send_quiet" },
          { type = "copy", from = "attributes.line.host", to = "attributes.host", on_error = "send_quiet" },
          { type = "copy", from = "attributes.line.ATLAS_EXEC_VERB", to = "attributes.verb", on_error = "send_quiet" },
          { type = "copy", from = "attributes.line.ATLAS_EXEC_EVENT", to = "attributes.event", on_error = "send_quiet" },
          { type = "remove", field = "attributes.line", on_error = "send_quiet" },
        ]

        output {
          logs = [otelcol.exporter.otlphttp.default.input]
        }
      }

      otelcol.exporter.otlphttp "default" {
        client {
          endpoint = sys.env("ATLAS_EXEC_LOG_ENDPOINT")
        }
        // Keep trying for as long as the receiver is down.
        retry_on_failure {
          max_interval     = "1m"
          max_elapsed_time = "0s"
        }
        sending_queue {
          storage = otelcol.storage.file.state.handler
        }
      }
    '';

    users = {
      knownGroups = [ account ];
      knownUsers = [ account ];
      groups.${account} = {
        gid = id;
        description = "Readers of the atlas exec record";
      };
      users.${account} = {
        uid = id;
        gid = id;
        isHidden = true;
        createHome = false;
        shell = null;
        description = "atlas exec record shipper";
      };
    };

    # By id: on the first switch this runs before the account exists.
    system.activationScripts.preActivation.text = lib.mkAfter ''
      /usr/bin/install -d -m 0700 -o ${toString id} -g ${toString id} ${stateDir} ${stateDir}/otelcol
    '';

    launchd.daemons.atlas-exec-log = {
      serviceConfig = {
        Label = "io.olympus.atlas-exec-log";
        # Wait for the store: launchd starts daemons before the /nix volume is mounted (server-ci-runner.nix).
        ProgramArguments = [
          "/bin/sh"
          "-c"
          (lib.concatStringsSep " " [
            "/bin/wait4path /nix/store && exec ${start} ${lib.getExe pkgs.grafana-alloy} run"
            "--stability.level=public-preview"
            "--disable-reporting"
            "--server.http.listen-addr=127.0.0.1:12345"
            "--server.http.enable-pprof=false"
            "--server.http.disable-support-bundle"
            "--storage.path=${stateDir}"
            "${configFile}"
          ])
        ];
        UserName = account;
        GroupName = account;
        Umask = 63; # 0077
        RunAtLoad = true;
        KeepAlive = true;
        ThrottleInterval = 30;
        ProcessType = "Background";
        # In the account's own directory: a macOS upgrade can replace /var/log (olympus-sdk#1261).
        StandardOutPath = "${stateDir}/alloy.log";
        StandardErrorPath = "${stateDir}/alloy.log";
      };
    };

    assertions = [
      {
        assertion = cfg.endpoint != null;
        message = "d.atlasExecLog.endpoint is required: there is no default destination for the exec record.";
      }
    ];
  };
}
