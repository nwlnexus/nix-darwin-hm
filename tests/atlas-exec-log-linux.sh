#!/usr/bin/env bash
# Behaviour test for the Alloy config of system/linux/atlas-exec-log.nix (olympus-sdk#1656): the config a Linux host
# gets, with only its paths and endpoint changed, reads a made-up journal and sends it over OTLP to a real Loki, through
# a collector as in the cluster. The entries must have the labels the alert rules select on. Sample entries only.
#   bash tests/atlas-exec-log-linux.sh      (x86_64-linux; needs nix, python3, curl and jq; `just test-atlas-exec-log-linux`)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
pids=()
cleanup() {
  [ "${#pids[@]}" -eq 0 ] || kill -9 "${pids[@]}" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else fail=1; printf 'FAIL %s\n  got  %s\n  want %s\n' "$1" "$2" "$3"; fi; }

read -r grpc loki lokigrpc http1 http2 < <(python3 -c '
import socket
s = [socket.socket() for _ in range(5)]
[x.bind(("127.0.0.1", 0)) for x in s]
print(*[x.getsockname()[1] for x in s])')

cd "$here/.."
sm='(import ./tests/lib/linux-exec-log.nix (builtins.getFlake (toString ./.)) { enable = true; endpoint = "http://127.0.0.1:'"$grpc"'"; })'
nix eval --impure --raw --expr "$sm.d.atlasExecLog.alloyConfig" >"$tmp/orig.alloy"
pkg() { nix build --impure --no-link --print-out-paths --expr "$1" | tail -n 1; }
nixpkgs='(import (builtins.getFlake (toString ./.)).inputs.nixpkgs-stable { system = "x86_64-linux"; })'
alloy="$(nix eval --impure --raw --expr "$sm.systemd.services.olympus-exec-record.serviceConfig.ExecStart" | cut -d' ' -f1)"
nix build --no-link "${alloy%/bin/*}" 2>/dev/null || pkg "(import (builtins.getFlake (toString ./.)).inputs.system-manager.inputs.nixpkgs { system = \"x86_64-linux\"; }).grafana-alloy" >/dev/null
lokibin="$(pkg "$nixpkgs.grafana-loki")/bin/loki"
remote="$(pkg "$nixpkgs.systemd")/lib/systemd/systemd-journal-remote"

mkdir -p "$tmp/journal" "$tmp/state/otelcol" "$tmp/state2"
# entry AGE_SECONDS IDENTIFIER UNIT UID ID VERB EVENT: one entry in journald's export format.
entry() {
  local us=$((($(date +%s) - $1) * 1000000))
  printf '__REALTIME_TIMESTAMP=%s\n__MONOTONIC_TIMESTAMP=%s\n_BOOT_ID=00000000000040008000000000000001\n' "$us" "$us"
  printf '_MACHINE_ID=00000000000040008000000000000002\n_HOSTNAME=linux-1\nSYSLOG_IDENTIFIER=%s\n_SYSTEMD_UNIT=%s\n_UID=%s\n' "$2" "$3" "$4"
  printf 'ATLAS_EXEC_COMMAND_ID=%s\nATLAS_EXEC_VERB=%s\nATLAS_EXEC_EVENT=%s\nATLAS_EXEC_COMMAND=echo "a"\nMESSAGE=m\n\n' "$5" "$6" "$7"
}
{
  entry 90 atlas-exec atlas-privileged.service 0 c-real exec-adhoc start
  entry 80 atlas-exec user@1000.service 1000 c-forged run start
  entry 70 atlas-privileged atlas-privileged.service 0 c-other run start
} | "$remote" -o "$tmp/journal/system.journal" - 2>/dev/null

sed -e "s#/var/lib/atlas-exec-log#$tmp/state#g" -e "s#max_age        = \"48h\"#&\n  path           = \"$tmp/journal\"#" "$tmp/orig.alloy" >"$tmp/test.alloy"
"$alloy" validate --stability.level=public-preview "$tmp/orig.alloy"
echo "ok   alloy validate accepts the config"

cat >"$tmp/collector.alloy" <<X
otelcol.receiver.otlp "in" {
  grpc { endpoint = "127.0.0.1:$grpc" }
  output { logs = [otelcol.exporter.otlphttp.loki.input] }
}
otelcol.exporter.otlphttp "loki" {
  client { endpoint = "http://127.0.0.1:$loki/otlp" }
}
X
cat >"$tmp/loki.yaml" <<X
auth_enabled: false
server: { http_listen_address: 127.0.0.1, http_listen_port: $loki, grpc_listen_address: 127.0.0.1, grpc_listen_port: $lokigrpc, log_level: error }
common:
  path_prefix: $tmp/loki
  replication_factor: 1
  instance_addr: 127.0.0.1
  ring: { kvstore: { store: inmemory }, instance_addr: 127.0.0.1 }
  storage: { filesystem: { chunks_directory: $tmp/loki/chunks, rules_directory: $tmp/loki/rules } }
schema_config:
  configs: [{ from: "2024-01-01", store: tsdb, object_store: filesystem, schema: v13, index: { prefix: i_, period: 24h } }]
analytics: { reporting_enabled: false }
X
"$lokibin" -config.file="$tmp/loki.yaml" >"$tmp/loki.log" 2>&1 &
pids+=($!)
start_alloy() { "$alloy" run --stability.level=public-preview --disable-reporting --server.http.listen-addr="127.0.0.1:$2" --storage.path="$3" "$1" >>"$4" 2>&1 & }
start_alloy "$tmp/test.alloy" "$http1" "$tmp/state" "$tmp/alloy.log"
pids+=($!)
# The receiver comes up late: the queue must hold the entries until then.
sleep 5
until curl -sf "http://127.0.0.1:$loki/ready" >/dev/null; do sleep 1; done
start_alloy "$tmp/collector.alloy" "$http2" "$tmp/state2" "$tmp/collector.log"
pids+=($!)

q() { curl -sS -G "http://127.0.0.1:$loki/loki/api/v1/query" --data-urlencode "query=$1" | jq -c '[.data.result[].metric] | sort'; }
all='sum by (host, systemd_unit, uid, verb, event, id) (count_over_time({service_name="atlas-exec"} | json id="ATLAS_EXEC_COMMAND_ID" [1h]))'
for _ in $(seq 60); do [ "$(q "$all" | jq length)" -lt 2 ] || break; sleep 1; done
sleep 3
check "only the record is sent, with the labels of the rules" "$(q "$all" | jq -c 'map([.id, .host, .systemd_unit, .uid, .verb, .event] | join(" ")) | sort')" \
  '["c-forged linux-1 user@1000.service 1000 run start","c-real linux-1 atlas-privileged.service 0 exec-adhoc start"]'
check "the helper's entry passes the rules' trust filter, the forged one does not" \
  "$(q 'sum by (id) (count_over_time({service_name="atlas-exec"} | event="start" | systemd_unit="atlas-privileged.service" or uid="0" | json id="ATLAS_EXEC_COMMAND_ID" [1h]))')" '[{"id":"c-real"}]'
check "each entry is sent once, at its own time" \
  "$(curl -sS -G "http://127.0.0.1:$loki/loki/api/v1/query_range" --data-urlencode 'query={service_name="atlas-exec"}' | jq -c --argjson now "$(date +%s)" '[.data.result[].values[] | ($now - (.[0] | tonumber / 1e9)) > 60]')" '[true,true]'

[ "$fail" -eq 0 ] || { tail -n 20 "$tmp/alloy.log" "$tmp/collector.log"; exit 1; }
