# Ship this Linux host's atlas exec record to a log store (d.atlasExecLog; olympus-sdk#1656). The macOS module of the
# same name is system/darwin/atlas-exec-log.nix.
#
# The atlas root helper writes one journal entry per fleet command (SYSLOG_IDENTIFIER=atlas-exec). A record on the host
# is not evidence once the host's root is lost, so Grafana Alloy sends each entry, and nothing else from the journal, to
# an OTLP receiver. Cluster nodes do not need this: a DaemonSet does it there (olympus-gitops, alloy-atlas-exec).
#
# - Any local user can write that identifier. The journal's own fields _SYSTEMD_UNIT and _UID, which a user cannot
#   set, go along as systemd_unit and uid: the alert rules use them to tell the helper's entries from a forged one.
# - A line can hold a full command. Alloy runs as a throwaway user in the systemd-journal group; its state is 0700, and
#   its HTTP server is on loopback without the profiler and the support bundle, as on the Macs.
# - The read position and the send queue are on disk, so a restart or a receiver that is down loses nothing.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.d.atlasExecLog;
  stateDir = "/var/lib/atlas-exec-log";
  fields = {
    _HOSTNAME = "host";
    _SYSTEMD_UNIT = "systemd_unit";
    _UID = "uid";
    ATLAS_EXEC_VERB = "verb";
    ATLAS_EXEC_EVENT = "event";
  };
in
{
  options.d.atlasExecLog = {
    enable = lib.mkEnableOption "shipping the atlas exec record (journal entries with the identifier atlas-exec) to an OTLP receiver";
    endpoint = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "https?://[^\"[:space:]]+");
      default = null;
      example = "https://otlp.example.com:4317";
      description = ''
        URL of the OTLP/gRPC receiver. Required. The lines hold full commands: use a receiver that only takes data in,
        over an encrypted path.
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
        level = "info"
      }

      otelcol.storage.file "state" {
        directory = "${stateDir}/otelcol"
      }

      loki.relabel "atlas_exec" {
        forward_to = []
      ${
        lib.concatStrings (
          lib.mapAttrsToList (from: to: ''
            rule {
              source_labels = ["__journal_${lib.toLower from}"]
              target_label  = "${to}"
            }
          '') fields
        )
      }}

      loki.source.journal "atlas_exec" {
        matches        = "SYSLOG_IDENTIFIER=atlas-exec"
        format_as_json = true
        max_age        = "48h"
        relabel_rules  = loki.relabel.atlas_exec.rules
        forward_to     = [otelcol.receiver.loki.atlas_exec.receiver]
      }

      otelcol.receiver.loki "atlas_exec" {
        output {
          logs = [otelcol.processor.transform.atlas_exec.input]
        }
      }

      // service.name becomes the stream label service_name; the attributes become labels of each entry.
      otelcol.processor.transform "atlas_exec" {
        log_statements {
          context    = "log"
          statements = [
            `set(resource.attributes["service.name"], "atlas-exec")`,
            `keep_keys(log.attributes, ["${lib.concatStringsSep "\", \"" (lib.attrValues fields)}"])`,
          ]
        }
        output {
          logs = [otelcol.exporter.otlp.default.input]
        }
      }

      otelcol.exporter.otlp "default" {
        client {
          endpoint = "${toString cfg.endpoint}"
          tls {
            insecure = ${lib.boolToString (lib.hasPrefix "http://" (toString cfg.endpoint))}
          }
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

    # Not `atlas-exec-…`: atlas's root helper stops every unit of that name when it starts (its own command units).
    systemd.services.olympus-exec-record = {
      description = "Ship the atlas exec record";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        ExecStart = lib.concatStringsSep " " [
          "${lib.getExe pkgs.grafana-alloy} run"
          "--stability.level=public-preview"
          "--disable-reporting"
          "--server.http.listen-addr=127.0.0.1:12346"
          "--server.http.enable-pprof=false"
          "--server.http.disable-support-bundle"
          "--storage.path=${stateDir}"
          "${pkgs.writeText "atlas-exec-log.alloy" cfg.alloyConfig}"
        ];
        DynamicUser = true;
        SupplementaryGroups = [ "systemd-journal" ];
        StateDirectory = "atlas-exec-log atlas-exec-log/otelcol";
        StateDirectoryMode = "0700";
        UMask = "0077";
        Restart = "always";
        RestartSec = 30;
        CapabilityBoundingSet = "";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateDevices = true;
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
