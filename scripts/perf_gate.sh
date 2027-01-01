#!/usr/bin/env bash
#
# Automated Phase E performance gate (runs with ONEAGENT_DEBUG=1).
#
# Gates:
#   1. Three-platform Go binaries (darwin/linux/windows) each < 18 MiB
#   2. Go daemon cold start -> authenticated UDS auth.hello < 500 ms
#   3. Swift UDSIPCClient <-> Go daemon RTT P99 < 5 ms (200 sequential daemon.status calls)
#   4. Idle/light total RSS (macOS App + bundled Go daemon) < 150 MB
#
# Thresholds can be overridden via PERF_DAEMON_COLD_START_MAX_MS,
# PERF_UDS_RTT_P99_MAX_MS, PERF_TOTAL_RSS_MAX_MB, PERF_BINARY_MAX_BYTES,
# PERF_RTT_SAMPLES. Set PERF_SKIP_BUNDLE=1 to reuse dist/OneAgent.app.
# No boot tokens or credentials are printed by this script or its probes.

set -euo pipefail

export ONEAGENT_DEBUG=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

MAX_COLD_MS="${PERF_DAEMON_COLD_START_MAX_MS:-500}"
MAX_RTT_P99_MS="${PERF_UDS_RTT_P99_MAX_MS:-5}"
MAX_RSS_MB="${PERF_TOTAL_RSS_MAX_MB:-150}"
MAX_BINARY_BYTES="${PERF_BINARY_MAX_BYTES:-$((18 * 1024 * 1024))}"
RTT_SAMPLES="${PERF_RTT_SAMPLES:-200}"
RTT_WARMUP="${PERF_RTT_WARMUP:-20}"

TMP_DIR="$(mktemp -d /tmp/oa-perf.XXXXXX)"
DAEMON_PID=""

cleanup() {
  if [[ -n "$DAEMON_PID" ]]; then
    kill "$DAEMON_PID" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      if ! kill -0 "$DAEMON_PID" 2>/dev/null; then
        break
      fi
      sleep 0.1
    done
    if kill -0 "$DAEMON_PID" 2>/dev/null; then
      kill -9 "$DAEMON_PID" 2>/dev/null || true
    fi
    DAEMON_PID=""
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

log() {
  printf '[perf_gate] %s\n' "$*"
}

die() {
  printf '[perf_gate] FAIL: %s\n' "$*" >&2
  exit 1
}

log "ONEAGENT_DEBUG=${ONEAGENT_DEBUG}"

# ---------------------------------------------------------------------------
# 1. Three-platform Go binary size gate (< 18 MiB each)
# ---------------------------------------------------------------------------
log "building three-platform CGO_ENABLED=0 binaries..."
make build-all >/dev/null

for entry in "darwin:bin/darwin/arm64/oneagent" "linux:bin/linux/oneagent" "windows:bin/windows/oneagent.exe"; do
  platform="${entry%%:*}"
  path="${entry#*:}"
  [[ -f "$path" ]] || die "$platform binary missing: $path"
  size="$(wc -c < "$path" | tr -d ' ')"
  mb="$(python3 -c 'import sys; print(f"{int(sys.argv[1]) / 1048576.0:.2f}")' "$size")"
  log "binary_${platform}_bytes=${size} binary_${platform}_mib=${mb}"
  if (( size >= MAX_BINARY_BYTES )); then
    die "$platform binary is ${size} bytes (>= ${MAX_BINARY_BYTES} byte 18 MiB limit)"
  fi
done

# ---------------------------------------------------------------------------
# 2. Daemon cold start < 500 ms (launch -> auth.hello authenticated)
# ---------------------------------------------------------------------------
log "measuring Go daemon cold start with ONEAGENT_DEBUG=1..."
mkdir -p "$TMP_DIR/cold-data"
python3 - "$TMP_DIR/cold.json" "$TMP_DIR/cold-data" "$REPO_ROOT/bin/darwin/arm64/oneagent" <<'PY'
import json
import os
import socket
import struct
import subprocess
import sys
import time

out_path, data_dir, daemon_bin = sys.argv[1:4]
os.makedirs(data_dir, exist_ok=True)
run_dir = os.path.join(data_dir, "run")
token_path = os.path.join(run_dir, "ipc_boot_token")
sock_path = os.path.join(run_dir, "oneagentd.sock")

env = os.environ.copy()
env["ONEAGENT_DATA_DIR"] = data_dir
env["ONEAGENT_DEBUG"] = "1"

start = time.perf_counter()
proc = subprocess.Popen(
    [daemon_bin, "daemon", "--debug"],
    env=env,
    stdin=subprocess.DEVNULL,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
    start_new_session=True,
)
deadline = start + 5.0
cold_ms = None
last_err = None


def recv_exact(sock, count):
    buf = b""
    while len(buf) < count:
        chunk = sock.recv(count - len(buf))
        if not chunk:
            raise EOFError("eof")
        buf += chunk
    return buf


while time.perf_counter() < deadline:
    rc = proc.poll()
    if rc is not None:
        raise SystemExit(f"daemon exited early rc={rc}")
    if os.path.exists(token_path) and os.path.exists(sock_path):
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(0.5)
        try:
            sock.connect(sock_path)
            with open(token_path, "r", encoding="utf-8") as handle:
                token = handle.read().strip()
            if not token:
                raise ValueError("empty boot token")
            request = json.dumps(
                {
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "auth.hello",
                    "params": {"ipc_boot_token": token},
                    "trace_id": "trc_perf_cold_start",
                },
                separators=(",", ":"),
            ).encode("utf-8")
            token = ""
            sock.sendall(struct.pack(">I", len(request)) + request)
            header = recv_exact(sock, 4)
            (length,) = struct.unpack(">I", header)
            if length <= 0 or length > 16 * 1024 * 1024:
                raise ValueError("invalid response frame length")
            body = recv_exact(sock, length)
            response = json.loads(body.decode("utf-8"))
            if not response.get("result", {}).get("authenticated"):
                raise ValueError("auth.hello not authenticated")
            cold_ms = (time.perf_counter() - start) * 1000.0
            sock.close()
            break
        except Exception as exc:  # retry until socket/auth ready
            last_err = type(exc).__name__ + ":" + str(exc)
            try:
                sock.close()
            except Exception:
                pass
    time.sleep(0.002)

if cold_ms is None:
    try:
        os.kill(proc.pid, 15)
    except Exception:
        pass
    raise SystemExit(f"daemon did not become ready within 5s (last_err={last_err})")

with open(out_path, "w", encoding="utf-8") as handle:
    json.dump({"pid": proc.pid, "cold_start_ms": round(cold_ms, 3)}, handle)
PY

DAEMON_PID="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$TMP_DIR/cold.json")"
python3 - "$TMP_DIR/cold.json" "$MAX_COLD_MS" <<'PY'
import json
import sys

meta = json.load(open(sys.argv[1], encoding="utf-8"))
max_ms = float(sys.argv[2])
measured = float(meta["cold_start_ms"])
print(f"[perf_gate] cold_start_ms={measured:.3f} threshold_ms={max_ms:g}")
if measured >= max_ms:
    raise SystemExit(f"cold start gate failed: {measured:.3f} ms >= {max_ms:g} ms")
PY

# ---------------------------------------------------------------------------
# 3. Swift <-> Go UDS RTT P99 < 5 ms under ONEAGENT_DEBUG=1
# ---------------------------------------------------------------------------
log "building Swift UDS perf probe (OneAgentPerfProbe)..."
swift build -c release --package-path "$REPO_ROOT/clients/macos" --product OneAgentPerfProbe >/dev/null
PROBE_BIN="$(swift build -c release --show-bin-path --package-path "$REPO_ROOT/clients/macos")/OneAgentPerfProbe"
[[ -x "$PROBE_BIN" ]] || die "Swift perf probe binary not found: $PROBE_BIN"

log "measuring Swift UDSIPCClient <-> Go daemon RTT (${RTT_SAMPLES} samples)..."
ONEAGENT_DEBUG=1 "$PROBE_BIN" \
  --data-dir "$TMP_DIR/cold-data" \
  --samples "$RTT_SAMPLES" \
  --warmup "$RTT_WARMUP" > "$TMP_DIR/rtt.json"

python3 - "$TMP_DIR/rtt.json" "$MAX_RTT_P99_MS" <<'PY'
import json
import sys

result = json.load(open(sys.argv[1], encoding="utf-8"))
max_ms = float(sys.argv[2])
p99 = float(result["rtt_p99_ms"])
print(
    "[perf_gate] rtt_p50_ms={:.3f} rtt_p95_ms={:.3f} rtt_p99_ms={:.3f} rtt_max_ms={:.3f} samples={} threshold_ms={:g}".format(
        float(result["rtt_p50_ms"]),
        float(result["rtt_p95_ms"]),
        p99,
        float(result["rtt_max_ms"]),
        int(result["samples"]),
        max_ms,
    )
)
if not result.get("diagnostics_enabled"):
    raise SystemExit("perf probe did not run with diagnostics enabled (ONEAGENT_DEBUG=1)")
if p99 >= max_ms:
    raise SystemExit(f"UDS RTT P99 gate failed: {p99:.3f} ms >= {max_ms:g} ms")
PY

# Stop the cold-start daemon before the RSS gate.
kill "$DAEMON_PID" 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if ! kill -0 "$DAEMON_PID" 2>/dev/null; then
    break
  fi
  sleep 0.1
done
if kill -0 "$DAEMON_PID" 2>/dev/null; then
  kill -9 "$DAEMON_PID" 2>/dev/null || true
fi
DAEMON_PID=""

# ---------------------------------------------------------------------------
# 4. Idle/light total RSS (macOS App + bundled Go daemon) < 150 MB
# ---------------------------------------------------------------------------
if [[ "${PERF_SKIP_BUNDLE:-0}" != "1" ]]; then
  log "assembling macOS app bundle for RSS measurement..."
  bash "$REPO_ROOT/clients/macos/scripts/bundle_app.sh" >/dev/null
fi
APP_BIN="$REPO_ROOT/dist/OneAgent.app/Contents/MacOS/OneAgent"
[[ -x "$APP_BIN" ]] || die "macOS app binary missing: $APP_BIN (run clients/macos/scripts/bundle_app.sh)"

RSS_DATA="$TMP_DIR/rss-data"
RSS_SHOT="$TMP_DIR/rss.png"
mkdir -p "$RSS_DATA"
log "launching macOS App in light/screenshot idle mode to sample App + daemon RSS..."
set +e
ONEAGENT_DEBUG=1 "$APP_BIN" \
  --debug \
  --theme light \
  --lang en-US \
  --data-dir "$RSS_DATA" \
  --screenshot "$RSS_SHOT" \
  >"$TMP_DIR/app.stdout" 2>"$TMP_DIR/app.stderr"
APP_RC=$?
set -e
if [[ "$APP_RC" -ne 0 ]]; then
  cat "$TMP_DIR/app.stderr" >&2 || true
  die "macOS app screenshot/RSS run failed with exit code $APP_RC"
fi
[[ -s "$RSS_SHOT" ]] || die "macOS app did not write screenshot evidence: $RSS_SHOT"

RSS_LOG="$RSS_DATA/logs/macos-debug.jsonl"
[[ -f "$RSS_LOG" ]] || die "macOS diagnostics log missing: $RSS_LOG"

python3 - "$RSS_LOG" "$MAX_RSS_MB" <<'PY'
import json
import sys

log_path = sys.argv[1]
max_mb = float(sys.argv[2])
samples = []
with open(log_path, "r", encoding="utf-8") as handle:
    for line in handle:
        line = line.strip()
        if not line:
            continue
        try:
            record = json.loads(line)
        except json.JSONDecodeError:
            continue
        if record.get("op") == "memory.sample" and "daemon_rss_mb" in record:
            samples.append(record)
if not samples:
    raise SystemExit("no memory.sample record with daemon_rss_mb found in macOS diagnostics log")
record = samples[-1]
app_mb = float(record.get("rss_mb") or 0.0)
daemon_mb = float(record.get("daemon_rss_mb") or 0.0)
total_mb = app_mb + daemon_mb
print(
    "[perf_gate] rss_app_mb={:.2f} rss_daemon_mb={:.2f} rss_total_mb={:.2f} threshold_mb={:g}".format(
        app_mb, daemon_mb, total_mb, max_mb
    )
)
if app_mb <= 0.0 or daemon_mb <= 0.0:
    raise SystemExit(f"invalid RSS sample: app={app_mb} daemon={daemon_mb}")
if total_mb >= max_mb:
    raise SystemExit(f"total RSS gate failed: {total_mb:.2f} MB >= {max_mb:g} MB")
PY

log "all performance gates passed"
