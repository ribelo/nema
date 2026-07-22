#!/usr/bin/env bash
set -euo pipefail

duration_seconds=${1:-600}
case "$duration_seconds" in
  ''|*[!0-9]*) echo "duration must be a positive integer number of seconds" >&2; exit 64 ;;
  0) echo "duration must be greater than zero" >&2; exit 64 ;;
esac

repo=$(cd "$(dirname "$0")/.." && pwd)
root=$(mktemp -d /tmp/nema-idle-soak.XXXXXX)
pid=

cleanup() {
  if [[ -n "${pid:-}" ]] && kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || true
    for _ in $(seq 1 40); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
      kill -KILL "$pid" 2>/dev/null || true
    fi
    wait "$pid" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

mkdir -p "$root/config/nema" "$root/state" "$root/vault"
for document in $(seq 1 200); do
  {
    printf '# Document %03d\n\n' "$document"
    for section in $(seq 1 5); do
      printf '## Section %d\n\nidle soak document %03d section %d\n\n' \
        "$section" "$document" "$section"
    done
  } >"$root/vault/document-$document.md"
done

port=$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)

cat >"$root/config/nema/config.toml" <<EOF
vault = "$root/vault"
bind = "127.0.0.1:$port"

[embedding]
model = "idle-soak-model"
dimensions = 8
quiet_period_seconds = 3600
EOF

cd "$repo"
dune build bin/nema/main.exe

EIO_BACKEND=${EIO_BACKEND:-posix} \
OPENROUTER_API_KEY=nema-idle-soak-unused \
XDG_CONFIG_HOME="$root/config" \
XDG_STATE_HOME="$root/state" \
  _build/default/bin/nema/main.exe serve >"$root/service.log" 2>&1 &
pid=$!

ready=false
for _ in $(seq 1 120); do
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "isolated service exited before readiness" >&2
    cat "$root/service.log" >&2
    exit 1
  fi
  if curl -fsS "http://127.0.0.1:$port/health" \
      | jq -e '.ready == true and .embedding.worker_state == "waiting"' \
      >/dev/null 2>&1; then
    ready=true
    break
  fi
  sleep 0.25
done
if [[ "$ready" != true ]]; then
  echo "isolated service did not become ready and waiting" >&2
  cat "$root/service.log" >&2
  exit 1
fi

sleep 5
samples="$root/samples.tsv"
printf 'epoch\trss_kb\tcpu_ticks\tvoluntary_ctx\tinvoluntary_ctx\tsyscr\n' >"$samples"

sample() {
  local epoch rss cpu voluntary involuntary syscr
  epoch=$(date +%s)
  rss=$(awk '/^VmRSS:/{print $2}' "/proc/$pid/status")
  cpu=$(awk '{print $14+$15}' "/proc/$pid/stat")
  voluntary=$(awk '/^voluntary_ctxt_switches:/{print $2}' "/proc/$pid/status")
  involuntary=$(awk '/^nonvoluntary_ctxt_switches:/{print $2}' "/proc/$pid/status")
  syscr=$(awk '/^syscr:/{print $2}' "/proc/$pid/io")
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$epoch" "$rss" "$cpu" "$voluntary" "$involuntary" "$syscr" \
    >>"$samples"
}

sample
for _ in $(seq 1 "$duration_seconds"); do
  sleep 1
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "isolated service exited during soak" >&2
    cat "$root/service.log" >&2
    exit 1
  fi
  sample
done

awk -F '\t' '
  NR == 2 { t0=$1; rss0=$2; cpu0=$3; v0=$4; nv0=$5; reads0=$6 }
  NR > 1 { t1=$1; rss1=$2; cpu1=$3; v1=$4; nv1=$5; reads1=$6 }
  END {
    elapsed=t1-t0;
    cpu_percent=elapsed > 0 ? ((cpu1-cpu0)/100/elapsed)*100 : 0;
    printf "duration_seconds=%d\n", elapsed;
    printf "rss_start_kb=%d\n", rss0;
    printf "rss_end_kb=%d\n", rss1;
    printf "rss_growth_kb=%d\n", rss1-rss0;
    printf "cpu_percent_of_one_core=%.4f\n", cpu_percent;
    printf "voluntary_context_switches=%d\n", v1-v0;
    printf "involuntary_context_switches=%d\n", nv1-nv0;
    printf "read_syscalls=%d\n", reads1-reads0;
  }
' "$samples"
printf 'samples=%s\nservice_log=%s\n' "$samples" "$root/service.log"
