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
  };

  config = lib.mkIf cfg.enable {
    d.atlasExecLog.alloyConfig = ''
      logging {
        level = "warn"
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
          endpoint = "${toString cfg.endpoint}"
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
            "/bin/wait4path /nix/store && exec ${lib.getExe pkgs.grafana-alloy} run"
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
