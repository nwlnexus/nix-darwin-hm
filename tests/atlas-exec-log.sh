#!/usr/bin/env bash
# Behaviour tests for the Alloy config of system/darwin/atlas-exec-log.nix (olympus-sdk#1457 WP7): the config a Mac
# gets, with only its paths and endpoint changed, run by the same Alloy version (this system's build) against a
# throwaway receiver on loopback. Sample lines only.
#   bash tests/atlas-exec-log.sh            (needs nix and python3; `just test-atlas-exec-log`)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
alloy_pid="" recv_pid=""
cleanup() {
  [ -z "$alloy_pid" ] || kill -9 "$alloy_pid" 2>/dev/null || true
  [ -z "$recv_pid" ] || kill "$recv_pid" 2>/dev/null || true
  chmod -R u+rwx "$tmp" && rm -rf "$tmp"
}
trap cleanup EXIT
pass=0 fail=0

read -r port http < <(python3 -c '
import socket
s = [socket.socket() for _ in range(2)]
[x.bind(("127.0.0.1", 0)) for x in s]
print(*[x.getsockname()[1] for x in s])')

cd "$here/.."
host='(builtins.getFlake (toString ./.)).darwinConfigurations.data-hub'
# By name, as on a Mac: the start script must turn it into the address the system lookup gives.
on="($host.extendModules { modules = [ { d.atlasExecLog = {
  endpoint = $host.pkgs.lib.mkForce \"http://collector.invalid:$port\"; }; } ]; }).config.d.atlasExecLog"
nix eval --impure --raw --expr "$on.alloyConfig" >"$tmp/orig.alloy"
nix eval --impure --raw --expr "$on.startScript" >"$tmp/start.sh"
# Stands in for dscacheutil: answers what $tmp/dns holds.
printf '#!/bin/sh\n[ "$*" = "-q host -a name collector.invalid" ] && cat "%s/dns"\n' "$tmp" >"$tmp/lookup"
chmod +x "$tmp/lookup"
export ATLAS_EXEC_LOG_LOOKUP="$tmp/lookup"
printf 'name: collector.invalid\nipv6_address: ::1\n\nname: collector.invalid\nip_address: 127.0.0.1\n\n' >"$tmp/dns"
alloy="$(nix build --impure --no-link --print-out-paths --expr "let f = builtins.getFlake (toString ./.); in
  (import f.inputs.nixpkgs-stable { system = builtins.currentSystem; }).grafana-alloy")/bin/alloy"
want="$(nix eval --impure --raw --expr "$host.pkgs.grafana-alloy.version")"
"$alloy" --version | grep -qF "v$want" || { echo "FAIL alloy here is not the Macs' $want"; exit 1; }

# A 0310 directory stands in for the helper's 0710 one: the reader can open a name in it and cannot list it.
mkdir -p "$tmp/rec" "$tmp/state/otelcol"
chmod 0700 "$tmp/state"
sed -e "s#/var/lib/atlas-privileged#$tmp/rec#g" -e "s#/var/lib/atlas-exec-log#$tmp/state#g" \
  -e 's#max_interval     = "1m"#max_interval = "1s"#' "$tmp/orig.alloy" >"$tmp/test.alloy"

"$alloy" validate --stability.level=public-preview "$tmp/orig.alloy"
echo "ok   alloy validate accepts the config"

cat >"$tmp/recv.py" <<'PY'
import gzip, http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        b = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers.get("Content-Encoding") == "gzip":
            b = gzip.decompress(b)
        with open(sys.argv[2], "ab") as f:
            f.write(self.path.encode() + b"\n" + b + b"\n")
        self.send_response(200)
        self.send_header("Content-Type", "application/x-protobuf")
        self.send_header("Content-Length", "0")
        self.end_headers()
    def log_message(self, *a):
        pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY

receiver_up() { python3 "$tmp/recv.py" "$port" "$tmp/got" & recv_pid=$!; }
receiver_down() { kill "$recv_pid"; wait "$recv_pid" 2>/dev/null || true; recv_pid=""; }
alloy_up() {
  bash "$tmp/start.sh" "$alloy" run --stability.level=public-preview --disable-reporting --server.http.listen-addr="127.0.0.1:$http" \
    --storage.path="$tmp/state" "$tmp/test.alloy" >>"$tmp/alloy.log" 2>&1 &
  alloy_pid=$!
}
alloy_down() { kill "$1" "$alloy_pid"; wait "$alloy_pid" 2>/dev/null || true; alloy_pid=""; }

# put ID...: append one line per id, as the helper does.
put() {
  local id
  for id in "$@"; do
    printf '{"ts":"2026-12-21T10:00:00.000Z","host":"mac-1","ATLAS_EXEC_COMMAND_ID":"id-%s-","ATLAS_EXEC_VERB":"exec-adhoc","ATLAS_EXEC_EVENT":"start","ATLAS_EXEC_COMMAND":"echo \\"a\\"\\nid"}\n' "$id" >>"$tmp/rec/exec.log"
  done
}
rotate() {
  : >"$tmp/rec/new"
  mv "$tmp/rec/exec.log" "$tmp/rec/exec.log.1"
  mv "$tmp/rec/new" "$tmp/rec/exec.log"
}
count() { grep -aoF "$1" "$tmp/got" 2>/dev/null | wc -l; }
# once NAME ID...: every id arrives, and exactly once.
once() {
  local name=$1 id n bad=""
  shift
  for _ in $(seq 60); do
    bad=""
    for id in "$@"; do [ "$(count "id-$id-")" -ge 1 ] || bad="$bad $id"; done
    [ -n "$bad" ] || break
    sleep 0.5
  done
  sleep 2
  for id in "$@"; do
    n=$(count "id-$id-")
    [ "$n" -eq 1 ] || bad="$bad $id=$n"
  done
  if [ -z "$bad" ]; then pass=$((pass + 1)); echo "ok   $name"; else fail=$((fail + 1)); echo "FAIL $name:$bad"; fi
}

check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: got '$2', want '$3'"; fi; }
# start ENDPOINT: what Alloy would be given for it.
start() {
  sed "s#^endpoint=.*#endpoint=$1#" "$tmp/start.sh" >"$tmp/start-one.sh"
  bash "$tmp/start-one.sh" printenv ATLAS_EXEC_LOG_ENDPOINT 2>/dev/null || echo "exit $?"
}
cp "$tmp/dns" "$tmp/dns.both"
check "a name becomes its IPv4 address" "$(start http://collector.invalid:4318)" http://127.0.0.1:4318
check "an address stays" "$(start http://127.0.0.1:4318)" http://127.0.0.1:4318
check "an https name stays" "$(start https://collector.invalid:4318/x)" https://collector.invalid:4318/x
printf 'name: collector.invalid\nipv6_address: fd00::1\n' >"$tmp/dns"
check "an IPv6-only name, with a path" "$(start http://collector.invalid/x)" 'http://[fd00::1]/x'
: >"$tmp/dns"
check "no answer: do not start" "$(start http://collector.invalid:4318)" "exit 1"
mv "$tmp/dns.both" "$tmp/dns"

touch "$tmp/got"
receiver_up
chmod 0000 "$tmp/rec"
alloy_up
sleep 3
chmod 0310 "$tmp/rec"
put a1 a2
once "a record that opens after Alloy started is read from its start" a1 a2

for want in /v1/logs service.name atlas-exec mac-1 uid verb event exec-adhoc start; do
  if [ "$(count "$want")" -ge 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL not sent: $want"; fi
done

echo 'not json id-junk-' >>"$tmp/rec/exec.log"
once "a line that is not JSON is still sent" junk

put b1 b2; rotate; put b3 b4
once "a rotation while Alloy runs" b1 b2 b3 b4

alloy_down -TERM
put c1 c2; rotate; put c3 c4
alloy_up
once "a rotation while Alloy is stopped" c1 c2 c3 c4

receiver_down
put d1 d2
sleep 4
alloy_down -KILL
put d3; rotate; put d4
alloy_up
sleep 4
receiver_up
once "receiver down, Alloy killed and a rotation meanwhile" d1 d2 d3 d4
check "a failed delivery is in the log" "$(grep -c -m1 'Exporting failed' "$tmp/alloy.log")" 1
once "nothing was sent twice" a1 a2 b1 b2 b3 b4 c1 c2 c3 c4

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ] || { tail -n 20 "$tmp/alloy.log"; exit 1; }
