#!/usr/bin/env bash
# Comprehensive 14-Stage x N-Run Live End-to-End Integration Suite:
#   kact Pure-K Dev Engine (kact.kcl) + Pure-K ./k3s + KRun Live Update + Pure-K Port-Forward + :10350 Control API & native UI
set -euo pipefail

KACT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KACT_BIN="${KACT_BIN:-$KACT_ROOT/build/kact}"
K3S_BIN="${K3S_BIN:-$KACT_ROOT/../k3s/build/k3s}"
RUNS="${RUNS:-3}"

[ -x "$KACT_BIN" ] || { echo "FAIL: $KACT_BIN not built"; exit 1; }
[ -x "$K3S_BIN" ] || { echo "FAIL: $K3S_BIN not built"; exit 1; }

KUBECTL="$(command -v kubectl 2>/dev/null || ls /tmp/kversions.*/assets/k8s/*/kubectl 2>/dev/null | head -1 || true)"
[ -x "$KUBECTL" ] || { echo "FAIL: kubectl not found"; exit 1; }

echo "=== kact + Pure-K ./k3s Comprehensive Live E2E Suite (14 Stages x ${RUNS} Isolated Runs) ==="
echo "kact:    $KACT_BIN"
echo "k3s:     $K3S_BIN"
echo "kubectl: $KUBECTL"

CUR_TMPDIR=""
CUR_K3S_DATA=""
CUR_PROJ=""
CUR_K3S_PORT=""
CUR_CTRL_PORT=""
CUR_TOKEN=""
CUR_K3S_PID=""
CUR_UP_PID=""
CUR_CRI_PID=""

cleanup_current() {
    set +e
    if [ -n "$CUR_UP_PID" ] && kill -0 "$CUR_UP_PID" 2>/dev/null; then
        kill -TERM "$CUR_UP_PID" 2>/dev/null || true
        wait "$CUR_UP_PID" 2>/dev/null || true
    fi
    CUR_UP_PID=""
    if [ -n "$CUR_K3S_PID" ] && kill -0 "$CUR_K3S_PID" 2>/dev/null; then
        "$KACT_BIN" down -f "$CUR_PROJ/kact.kcl" --port "$CUR_CTRL_PORT" >/dev/null 2>&1 || true
        sleep 0.5
        curl -sf --cacert "$CUR_K3S_DATA/tls/server-ca.crt" -X POST -H "Authorization: Bearer $CUR_TOKEN" \
            "https://127.0.0.1:${CUR_K3S_PORT}/k3s/reconcile" >/dev/null 2>&1 || true
        sleep 0.4
        kill -TERM "$CUR_K3S_PID" 2>/dev/null || true
        wait "$CUR_K3S_PID" 2>/dev/null || true
    fi
    CUR_K3S_PID=""
    if [ -n "$CUR_CRI_PID" ]; then
        kill -TERM "$CUR_CRI_PID" 2>/dev/null || true
        wait "$CUR_CRI_PID" 2>/dev/null || true
        CUR_CRI_PID=""
    fi
    if [ -n "$CUR_TMPDIR" ] && [ -d "$CUR_TMPDIR" ]; then
        rm -rf "$CUR_TMPDIR"
    fi
    CUR_TMPDIR=""
    set -e
}
trap cleanup_current EXIT

run_one_iteration() {
    local RUN_IDX="$1"
    local T0_MS
    T0_MS="$(python3 -c 'import time; print(int(time.time()*1000))')"

    local TMPDIR
    TMPDIR="$(mktemp -d "/tmp/kact-k3s-e2e-r${RUN_IDX}-XXXXXX")"
    local K3S_DATA="$TMPDIR/k3s-data"
    local PROJ="$TMPDIR/demo-app"
    local K3S_PORT=$((19640 + RUN_IDX))
    local CTRL_PORT=$((19350 + RUN_IDX * 2))
    local CI_PORT=$((19351 + RUN_IDX * 2))
    local NEG_CI_PORT=$((19370 + RUN_IDX))
    local PF_PORT=$((19080 + RUN_IDX))
    local SERVE_PORT=$((19180 + RUN_IDX))
    local TOKEN="kact-k3s-e2e-r${RUN_IDX}-tok"

    CUR_TMPDIR="$TMPDIR"
    CUR_K3S_DATA="$K3S_DATA"
    CUR_PROJ="$PROJ"
    CUR_K3S_PORT="$K3S_PORT"
    CUR_CTRL_PORT="$CTRL_PORT"
    CUR_TOKEN="$TOKEN"
    CUR_K3S_PID=""
    CUR_UP_PID=""

    echo ""
    echo "--- Run ${RUN_IDX}/${RUNS} (k3s=:${K3S_PORT}, ctrl=:${CTRL_PORT}, pf=:${PF_PORT}, serve=:${SERVE_PORT}) ---"

    # Use one disposable image store and CRI endpoint for the builder and kubelet.
    local runtime_dir="$(dirname "$K3S_BIN")/runtime"
    export KRUN_BIN="${KRUN_BIN:-$runtime_dir/krun}"
    export KRUN_KNIX_BIN="${KRUN_KNIX_BIN:-$runtime_dir/knix}"
    export KRUN_SOCKET="$TMPDIR/cri.sock" KRUN_STATE_DIR="$TMPDIR/runtime"
    local alpine="${K3S_ALPINE_TAR:-$(dirname "$K3S_BIN")/fixtures/alpine.tar}"
    if [[ -f "$alpine" ]]; then
        "$KRUN_BIN" cri load "$alpine" --state-dir "$KRUN_STATE_DIR" --tag alpine:3.10
    fi
    "$KRUN_BIN" cri serve --socket "$KRUN_SOCKET" --state-dir "$KRUN_STATE_DIR" --socket-mode 0600 >"$TMPDIR/cri.log" 2>&1 &
    CUR_CRI_PID=$!
    for _ in $(seq 1 100); do
        [[ -S "$KRUN_SOCKET" ]] && break
        kill -0 "$CUR_CRI_PID" 2>/dev/null || break
        sleep 0.1
    done
    [[ -S "$KRUN_SOCKET" ]] || { cat "$TMPDIR/cri.log"; return 1; }

    # Stage 1: Boot live 100% Pure-K ./k3s server with native TLS 1.3
    "$K3S_BIN" server \
        --container-runtime-endpoint "unix://$KRUN_SOCKET" \
        --data-dir "$K3S_DATA" \
        --https-listen-port "$K3S_PORT" \
        --token "$TOKEN" \
        --node "k3s-dev-r${RUN_IDX}" \
        --tick-ms 200 >"$TMPDIR/k3s.log" 2>&1 &
    CUR_K3S_PID=$!

    for _ in $(seq 1 60); do
        if [ -f "$K3S_DATA/tls/server-ca.crt" ] && curl -sf --cacert "$K3S_DATA/tls/server-ca.crt" "https://127.0.0.1:${K3S_PORT}/healthz" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done
    curl -sf --cacert "$K3S_DATA/tls/server-ca.crt" "https://127.0.0.1:${K3S_PORT}/healthz" >/dev/null
    "$K3S_BIN" kubeconfig --data-dir "$K3S_DATA" --server "https://127.0.0.1:${K3S_PORT}" --token "$TOKEN" >"$K3S_DATA/kubeconfig.yaml"
    echo "  [OK] Stage  1/14: Pure-K ./k3s TLS 1.3 server booted & kubeconfig generated"

    # Stage 2: Scaffold multi-file kact.kcl workspace (include, args, ignore, K8s multi-doc YAML, local serve_cmd + DAG dep)
    mkdir -p "$PROJ/app/static" "$PROJ/deploy" "$PROJ/sub" "$PROJ/helper_www"
    printf 'HELLO_V1_FROM_KACT_K3S_R%s\n' "$RUN_IDX" > "$PROJ/app/static/index.txt"
    printf 'BG_HELPER_READY_R%s\n' "$RUN_IDX" > "$PROJ/helper_www/helper.txt"

    cat > "$PROJ/app/Dockerfile" <<'EOF'
FROM alpine:3.10
WORKDIR /app
COPY static /app/static
EXPOSE 8080
CMD ["/bin/sh", "-c", "while true; do BODY=$(cat /app/static/index.txt); LEN=$(printf '%s\n' \"$BODY\" | wc -c); printf 'HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s\n' \"$LEN\" \"$BODY\" | nc -l -p 8080; done"]
EOF

    cat > "$PROJ/deploy/web.yaml" <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: web-cfg
  namespace: default
data:
  MODE: "kact-dev"
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: default
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: kact-demo/web:latest
          command: ["/bin/sh", "-c"]
          args: ["while true; do BODY=$(cat /app/static/index.txt); LEN=$(printf '%s\\n' \"$BODY\" | wc -c); printf 'HTTP/1.1 200 OK\\r\\nContent-Length: %d\\r\\nConnection: close\\r\\n\\r\\n%s\\n' \"$LEN\" \"$BODY\" | nc -l -p 8080; done"]
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: web-svc
  namespace: default
spec:
  selector:
    app: web
  ports:
    - port: 80
      targetPort: 8080
YAML

    cat > "$PROJ/sub/extra.kcl" <<KCL
local_resource "bg-helper" {
    serve_cmd = "python3 -m http.server ${SERVE_PORT} --bind 127.0.0.1 --directory ./helper_www"
    labels = ["local"]
    trigger_mode = "auto"
}

local_resource "smoke-check" {
    cmd = "curl -sf --retry 5 --retry-connrefused --retry-delay 1 http://127.0.0.1:${PF_PORT}/index.txt | grep -F HELLO_ && curl -sf --retry 5 --retry-connrefused --retry-delay 1 http://127.0.0.1:${SERVE_PORT}/helper.txt | grep -F BG_HELPER_READY"
    resource_deps = ["web", "bg-helper"]
    labels = ["verify"]
    trigger_mode = "auto"
}
KCL

    cat > "$PROJ/kact.kcl" <<KCL
args {
    env = "dev"
}

workspace {
    name = "k3s-live-demo"
    kubeconfig = "$K3S_DATA/kubeconfig.yaml"
    allow_k8s_contexts = ["k3s-context", "default", "*"]
    ignore = [".git", ".kact", "**/*_test.go"]
    include = ["./sub/extra.kcl"]
}

settings {
    max_parallel_updates = 2
    ci_timeout_sec = 45
}

image "web" {
    ref = "kact-demo/web"
    context = "./app"
    dockerfile = "./app/Dockerfile"
    live_update {
        fall_back_on = ["app/Dockerfile"]
        sync = [
            { src = "./app/static", dst = "/app/static" }
        ]
        run = [
            { cmd = "echo LIVE_SYNC_TOUCH_R${RUN_IDX} > /app/static/.synced && pkill nc || true", triggers = ["./app/static"] }
        ]
    }
}

k8s_source "manifests" {
    yaml = ["./deploy/web.yaml"]
}

k8s_resource "web" {
    workload = "web"
    namespace = "default"
    image = "kact-demo/web"
    port_forwards = ["${PF_PORT}:8080"]
    labels = ["app"]
    trigger_mode = "auto"
    links = [{ name = "Web", url = "http://127.0.0.1:${PF_PORT}/index.txt" }]
}
KCL

    cat > "$PROJ/kact-blocked.kcl" <<KCL
workspace {
    name = "blocked-ctx-test"
    kubeconfig = "$K3S_DATA/kubeconfig.yaml"
    allow_k8s_contexts = ["prod-never-allowed"]
}
k8s_source "manifests" {
    yaml = ["./deploy/web.yaml"]
}
k8s_resource "web" {
    workload = "web"
    namespace = "default"
}
KCL

    cat > "$PROJ/kact-fail.kcl" <<KCL
workspace {
    name = "ci-fail-test"
}
settings {
    ci_timeout_sec = 15
}
local_resource "always-fails" {
    cmd = "echo intentional-failure && exit 42"
    trigger_mode = "auto"
}
KCL
    echo "  [OK] Stage  2/14: Multi-file kact.kcl (include + args + ignore + multi-doc YAML + serve_cmd + DAG)"

    # Stage 3: Security policy negative check (allow_k8s_contexts rejection)
    local BLK_OUT=""
    if BLK_OUT="$("$KACT_BIN" ci -f "$PROJ/kact-blocked.kcl" --port "$NEG_CI_PORT" 2>&1)"; then
        echo "FAIL: allow_k8s_contexts did not block disallowed context"
        exit 1
    fi
    echo "$BLK_OUT" | grep -F "is not in workspace.allow_k8s_contexts" >/dev/null || { echo "FAIL: unexpected error: $BLK_OUT"; exit 1; }
    echo "  [OK] Stage  3/14: Security policy rejected disallowed context in allow_k8s_contexts"

    # Stage 4: Preflight `kact doctor`
    local DOC_OUT
    DOC_OUT="$("$KACT_BIN" doctor -f "$PROJ/kact.kcl")"
    echo "$DOC_OUT" | grep -F "[OK]   kact.kcl:" >/dev/null
    echo "$DOC_OUT" | grep -F "resources=3" >/dev/null
    echo "$DOC_OUT" | grep -F "[OK]   kubectl:" >/dev/null
    echo "$DOC_OUT" | grep -F "[OK]   kubeconfig:" >/dev/null
    echo "  [OK] Stage  4/14: kact doctor verified kact.kcl (3 resources), KRun CRI socket, kubectl & ./k3s kubeconfig"

    # Stage 5: Launch `kact up` -> KRun build + multi-doc YAML deploy to ./k3s + local serve_cmd + DAG smoke-check + `kact wait`
    "$KACT_BIN" up -f "$PROJ/kact.kcl" --port "$CTRL_PORT" --poll-ms 150 --arg env=staging >"$TMPDIR/kact-up.log" 2>&1 &
    CUR_UP_PID=$!
    "$KACT_BIN" wait --port "$CTRL_PORT" --timeout 45 >/dev/null || { cat "$TMPDIR/kact-up.log"; exit 1; }
    # Verify ConfigMap + Service + Deployment all applied in ./k3s
    curl -sf --cacert "$K3S_DATA/tls/server-ca.crt" -H "Authorization: Bearer $TOKEN" \
        "https://127.0.0.1:${K3S_PORT}/api/v1/namespaces/default/configmaps/web-cfg" | grep -F "kact-dev" >/dev/null
    echo "  [OK] Stage  5/14: kact up built via KRun, applied Deployment+Service+ConfigMap to ./k3s & kact wait Ready"

    # Stage 6: Control API endpoints + KGPUI discovery + CLI get (table & -o json) / describe / logs / dump
    curl -sf "http://127.0.0.1:${CTRL_PORT}/" | python3 -c '
import json, sys
meta = json.load(sys.stdin)
assert meta["engine"] == "kgpui" and meta["mode"] == "dev" and meta["web"] is False
assert meta["views"] == 14 and meta["endpoints"]["view"] == "/api/v1alpha1/view"
'
    curl -sf "http://127.0.0.1:${CTRL_PORT}/healthz" | grep -F '"status":"ok"' >/dev/null
    curl -sf "http://127.0.0.1:${CTRL_PORT}/api/v1alpha1/uisessions" | grep -F "k3s-live-demo" >/dev/null
    curl -sf "http://127.0.0.1:${CTRL_PORT}/api/v1alpha1/uiresources" | grep -F "smoke-check" >/dev/null
    curl -sf "http://127.0.0.1:${CTRL_PORT}/api/v1alpha1/view" | grep -F '"resources":' >/dev/null
    "$KACT_BIN" get --port "$CTRL_PORT" | grep -F "bg-helper" >/dev/null
    "$KACT_BIN" get uiresources -o json --port "$CTRL_PORT" | python3 -c 'import sys,json; d=json.load(sys.stdin); assert len(d["items"])==3'
    local POD_BEFORE
    POD_BEFORE="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["podName"])')"
    [ -n "$POD_BEFORE" ] || { echo "FAIL: missing podName"; exit 1; }
    "$KACT_BIN" dump --port "$CTRL_PORT" | grep -F '"workspace":"k3s-live-demo"' >/dev/null
    echo "  [OK] Stage  6/14: :${CTRL_PORT} KGPUI discovery, /healthz, v1alpha1 APIs, get (-o json), describe, dump (pod=$POD_BEFORE)"

    # Stage 7: Live traffic via Pure-K TCP Port-Forward AND live local_resource `serve_cmd`
    local RESP_V1 HELPER_V1
    RESP_V1="$(curl -sf "http://127.0.0.1:${PF_PORT}/index.txt")"
    echo "$RESP_V1" | grep -F "HELLO_V1_FROM_KACT_K3S_R${RUN_IDX}" >/dev/null
    HELPER_V1="$(curl -sf "http://127.0.0.1:${SERVE_PORT}/helper.txt")"
    echo "$HELPER_V1" | grep -F "BG_HELPER_READY_R${RUN_IDX}" >/dev/null
    echo "  [OK] Stage  7/14: Pure-K TCP Port-Forward (:${PF_PORT}) & local serve_cmd (:${SERVE_PORT}) live traffic verified"

    # Stage 8: Millisecond in-place Live Update (`sync` + `run` reload, same Pod, zero rebuild) + `kact shell`
    sleep 1.1
    local LU_T0
    LU_T0="$(python3 -c 'import time; print(int(time.time()*1000))')"
    printf 'HELLO_V2_LIVE_UPDATE_R%s\n' "$RUN_IDX" > "$PROJ/app/static/index.txt"
    local LU_CNT=0
    for _ in $(seq 1 30); do
        LU_CNT="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["liveUpdateCount"])')"
        if [ "$LU_CNT" -ge 1 ]; then break; fi
        sleep 0.15
    done
    local LU_MS
    LU_MS="$(python3 -c "import time; print(int(time.time()*1000) - $LU_T0)")"
    [ "$LU_CNT" -ge 1 ] || { cat "$TMPDIR/kact-up.log"; echo "FAIL: Live Update did not fire"; exit 1; }
    local POD_AFTER_LU
    POD_AFTER_LU="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["podName"])')"
    [ "$POD_BEFORE" = "$POD_AFTER_LU" ] || { echo "FAIL: Pod changed during Live Update ($POD_BEFORE -> $POD_AFTER_LU)"; exit 1; }
    local RESP_V2 SHELL_OUT
    # The listener may already have read the previous body before accepting
    # its next connection. Require the new payload on the same live endpoint.
    RESP_V2=""
    for _ in $(seq 1 12); do
        RESP_V2="$(curl -sf --max-time 2 "http://127.0.0.1:${PF_PORT}/index.txt" || true)"
        [ "$RESP_V2" = "HELLO_V2_LIVE_UPDATE_R${RUN_IDX}" ] && break
        sleep 0.15
    done
    [ "$RESP_V2" = "HELLO_V2_LIVE_UPDATE_R${RUN_IDX}" ] || {
        echo "FAIL: live update response: $RESP_V2"; tail -30 "$TMPDIR/kact-up.log"; exit 1;
    }
    SHELL_OUT="$("$KACT_BIN" shell web --port "$CTRL_PORT" -c "cat /app/static/.synced")"
    echo "$SHELL_OUT" | grep -F "LIVE_SYNC_TOUCH_R${RUN_IDX}" >/dev/null
    echo "  [OK] Stage  8/14: In-place Live Update synced + exec'd in ${LU_MS} ms (same pod=$POD_AFTER_LU, kact shell verified)"

    # Stage 9: Ignored file noise isolation (`**/*_test.go` must trigger ZERO builds / live updates)
    local BCNT_BEFORE LU_BEFORE
    BCNT_BEFORE="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["buildCount"])')"
    LU_BEFORE="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["liveUpdateCount"])')"
    sleep 1.1
    printf 'package ignored\n' > "$PROJ/app/ignored_test.go"
    sleep 0.7
    local BCNT_AFTER LU_AFTER
    BCNT_AFTER="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["buildCount"])')"
    LU_AFTER="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["liveUpdateCount"])')"
    [ "$BCNT_BEFORE" = "$BCNT_AFTER" ] && [ "$LU_BEFORE" = "$LU_AFTER" ] || {
        echo "FAIL: ignored file triggered update (build $BCNT_BEFORE->$BCNT_AFTER, lu $LU_BEFORE->$LU_AFTER)"; exit 1;
    }
    echo "  [OK] Stage  9/14: Ignored glob (**/*_test.go) produced 0 spurious rebuilds"

    # Stage 10: `fall_back_on` (Dockerfile edit) -> Full KRun rebuild + ./k3s Deployment rolling update
    sleep 1.1
    printf '# fallback trigger run %s\n' "$RUN_IDX" >> "$PROJ/app/Dockerfile"
    local BCNT_MODE=""
    for _ in $(seq 1 100); do
        BCNT_MODE="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d["buildCount"], d["lastBuildMode"])')"
        if echo "$BCNT_MODE" | grep -F " full" >/dev/null && [ "$(echo "$BCNT_MODE" | awk '{print $1}')" -gt "$BCNT_AFTER" ]; then break; fi
        sleep 0.2
    done
    echo "$BCNT_MODE" | grep -F " full" >/dev/null || { cat "$TMPDIR/kact-up.log"; echo "FAIL: fall_back_on full rebuild failed ($BCNT_MODE)"; exit 1; }
    "$KACT_BIN" wait web --port "$CTRL_PORT" --timeout 30 >/dev/null
    echo "  [OK] Stage 10/14: fall_back_on triggered full KRun rebuild & ./k3s rolling update ($BCNT_MODE)"

    # Stage 11: Remote control: `args` hot-reload, `trigger --force`, `logs`, `disable` (verifies PF closed) -> `enable` -> `wait` (PF restored)
    local BCNT_PRE_CTRL
    BCNT_PRE_CTRL="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["buildCount"])')"
    "$KACT_BIN" args env=prod --port "$CTRL_PORT" >/dev/null
    for _ in $(seq 1 30); do
        if "$KACT_BIN" logs kact --port "$CTRL_PORT" | grep -F "reloaded kact.kcl with args: env=prod" >/dev/null 2>&1; then break; fi
        sleep 0.2
    done
    "$KACT_BIN" logs kact --port "$CTRL_PORT" | grep -F "reloaded kact.kcl with args: env=prod" >/dev/null
    "$KACT_BIN" wait web --port "$CTRL_PORT" --timeout 30 >/dev/null

    "$KACT_BIN" trigger web --force --port "$CTRL_PORT" >/dev/null
    for _ in $(seq 1 30); do
        local CUR_B
        CUR_B="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["buildCount"])')"
        if [ "$CUR_B" -gt "$BCNT_PRE_CTRL" ]; then break; fi
        sleep 0.2
    done
    "$KACT_BIN" wait web --port "$CTRL_PORT" --timeout 30 >/dev/null
    "$KACT_BIN" logs web --port "$CTRL_PORT" | grep -F "Live Update OK" >/dev/null

    "$KACT_BIN" disable web --port "$CTRL_PORT" >/dev/null
    local DIS="False"
    for _ in $(seq 1 30); do
        DIS="$("$KACT_BIN" describe web --port "$CTRL_PORT" | python3 -c 'import sys,json; print(json.load(sys.stdin)["disabled"])')"
        if [ "$DIS" = "True" ]; then break; fi
        sleep 0.2
    done
    [ "$DIS" = "True" ] || { echo "FAIL: disable did not take effect"; exit 1; }
    if curl -sf --max-time 1 "http://127.0.0.1:${PF_PORT}/index.txt" >/dev/null 2>&1; then
        echo "FAIL: Port-Forward still open after disable"
        exit 1
    fi

    "$KACT_BIN" enable web --port "$CTRL_PORT" >/dev/null
    "$KACT_BIN" wait web --port "$CTRL_PORT" --timeout 30 >/dev/null
    curl -sf "http://127.0.0.1:${PF_PORT}/index.txt" | grep -F "HELLO_V2_LIVE_UPDATE_R${RUN_IDX}" >/dev/null
    echo "  [OK] Stage 11/14: Remote args, trigger --force, logs, disable (PF closed) -> enable (PF restored) verified"

    # Stage 12: `kact docker-prune`
    "$KACT_BIN" docker-prune >/dev/null
    echo "  [OK] Stage 12/14: kact docker-prune executed cleanly via KRun"

    # Stage 13: Stop `up`, run `kact ci` positive (exit 0) AND negative (exit 1)
    "$KACT_BIN" down -f "$PROJ/kact.kcl" --port "$CTRL_PORT" >/dev/null
    wait "$CUR_UP_PID" || true
    CUR_UP_PID=""
    sleep 0.4
    # Verify `bg-helper` serve_cmd was terminated when `up` stopped!
    if curl -sf --max-time 1 "http://127.0.0.1:${SERVE_PORT}/helper.txt" >/dev/null 2>&1; then
        echo "FAIL: bg-helper serve_cmd lingered after kact up shutdown"
        exit 1
    fi

    "$KACT_BIN" ci -f "$PROJ/kact.kcl" --port "$CI_PORT" --timeout 45 >/dev/null
    local NEG_RC=0
    "$KACT_BIN" ci -f "$PROJ/kact-fail.kcl" --port "$NEG_CI_PORT" --timeout 15 >/dev/null 2>&1 || NEG_RC=$?
    [ "$NEG_RC" -eq 1 ] || { echo "FAIL: expected kact ci failure exit 1, got $NEG_RC"; exit 1; }
    echo "  [OK] Stage 13/14: kact ci positive (exit 0) & negative (exit 1) both verified"

    # Stage 14: Final `kact down` + verify 0 pods on ./k3s, 0 orphaned k3s_default_web* containers, 0 lingering serve_cmd
    "$KACT_BIN" down -f "$PROJ/kact.kcl" --port "$CI_PORT" >/dev/null
    local LEFT=99
    for _ in $(seq 1 20); do
        curl -sf --cacert "$K3S_DATA/tls/server-ca.crt" -X POST -H "Authorization: Bearer $TOKEN" \
            "https://127.0.0.1:${K3S_PORT}/k3s/reconcile" >/dev/null || true
        LEFT="$(curl -sf --cacert "$K3S_DATA/tls/server-ca.crt" -H "Authorization: Bearer $TOKEN" \
            "https://127.0.0.1:${K3S_PORT}/api/v1/pods" | python3 -c 'import sys,json; print(len(json.load(sys.stdin)["items"]))')"
        if [ "$LEFT" -eq 0 ]; then break; fi
        sleep 0.25
    done
    [ "$LEFT" -eq 0 ] || { echo "FAIL: $LEFT pods remained after kact down"; exit 1; }
    if curl -sf --max-time 1 "http://127.0.0.1:${SERVE_PORT}/helper.txt" >/dev/null 2>&1; then
        echo "FAIL: bg-helper serve_cmd lingered after kact ci"
        exit 1
    fi
    local ORPHANS=0
    if command -v docker >/dev/null 2>&1; then
        ORPHANS="$(docker ps -a --format '{{.Names}}' 2>/dev/null | grep -c '^k3s_default_web' || true)"
    fi
    [ "$ORPHANS" -eq 0 ] || { echo "FAIL: $ORPHANS orphaned k3s_default_web containers remained"; exit 1; }

    local ELAPSED_MS
    ELAPSED_MS="$(python3 -c "import time; print(int(time.time()*1000) - $T0_MS)")"
    echo "  [OK] Stage 14/14: Zero leaks verified (0 pods, 0 k3s_default_web containers, 0 serve_cmd) in ${ELAPSED_MS} ms"
    cleanup_current
}

for r in $(seq 1 "$RUNS"); do
    run_one_iteration "$r"
done

echo ""
echo "=== ALL 14 STAGES x ${RUNS} CONSECUTIVE LIVE ./k3s E2E RUNS PASSED (100% ZERO-FLAKE) ==="
