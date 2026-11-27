#!/usr/bin/env bash
# pool-check.sh - resource pools across several trees, OOM priority, and what a parent crash does.
#
#   rpc-<pid>.slice            stands in for harness.slice: caps ALL trees (400M)
#   ├─ rpc-<pid>-a.slice       tree A's pool (256M)
#   │  ├─ head-a               the head session
#   │  ├─ rpc-<pid>-a-c1.slice child "bound": BindsTo=head-a, --oom-score-adj=500
#   │  └─ rpc-<pid>-a-c2.slice child "survivor": survive-without-parent, no BindsTo
#   └─ rpc-<pid>-b.slice       tree B's pool (256M) with head-b
#
# Checks: two trees together can't exceed the top cap; inside a full pool the kernel kills the
# child, not the head; a crashed head takes its bound child down while the survivor keeps running
# (and shows up as an orphan); stopping a pool stops even the survivor.
#
# Usage: ./pool-check.sh [--keep]     Uses ~400M RAM for a few seconds. Cleans up after itself.

set -uo pipefail
KEEP=0; [[ "${1:-}" == "--keep" ]] && KEEP=1

if [[ -t 1 ]]; then G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; B=$'\e[1m'; N=$'\e[0m'; else G='' Y='' R='' B='' N=''; fi
FAILS=0 WARNS=0
pass() { echo "  ${G}PASS${N} $*"; }
warn() { echo "  ${Y}WARN${N} $*"; WARNS=$((WARNS + 1)); }
fail() { echo "  ${R}FAIL${N} $*"; FAILS=$((FAILS + 1)); }
info() { echo "       $*"; }
section() { echo; echo "${B}== $* ==${N}"; }
summary() {
  echo
  if (( FAILS > 0 )); then echo "${R}${B}${FAILS} FAIL${N}, ${WARNS} WARN"; exit 1
  elif (( WARNS > 0 )); then echo "${Y}${B}0 FAIL, ${WARNS} WARN${N}"
  else echo "${G}${B}All pool checks passed.${N}"; fi
}

ID="rpc-$$"
TOP="$ID.slice"; POOL_A="$ID-a.slice"; POOL_B="$ID-b.slice"; C1_SLICE="$ID-a-c1.slice"; C2_SLICE="$ID-a-c2.slice"
HEAD_A="$ID-head-a"; HEAD_B="$ID-head-b"; BOUND="$ID-bound"; SURV="$ID-survivor"
CONTAINERS=("$HEAD_A" "$HEAD_B" "$BOUND" "$SURV")
SLICES=("$TOP" "$POOL_A" "$POOL_B" "$C1_SLICE" "$C2_SLICE")
IMAGE="localhost/$ID-tools:latest"
UNITDIR="$HOME/.config/systemd/user"
QDIR="$HOME/.config/containers/systemd/$ID"
DDIR="$HOME/.local/share/$ID"
MB=$((1024 * 1024))

cleanup() {
  (( KEEP )) && { echo; info "--keep: left $QDIR, slices $ID-*, image $IMAGE"; return; }
  for c in "${CONTAINERS[@]}"; do systemctl --user stop "$c.service" >/dev/null 2>&1; done
  systemctl --user stop "${SLICES[@]}" >/dev/null 2>&1
  rm -rf "$QDIR"; for s in "${SLICES[@]}"; do rm -f "$UNITDIR/$s"; done
  systemctl --user daemon-reload >/dev/null 2>&1
  for c in "${CONTAINERS[@]}"; do systemctl --user reset-failed "$c.service" >/dev/null 2>&1; done
  podman rm -f -t 0 "${CONTAINERS[@]}" >/dev/null 2>&1
  podman rmi -f "$IMAGE" >/dev/null 2>&1
  rm -rf "$DDIR"
}
trap cleanup EXIT INT TERM

active() { [[ "$(systemctl --user is-active "$1" 2>/dev/null)" == "active" ]]; }
wait_for() { local t=$1; shift; for ((i = 0; i < t; i++)); do "$@" && return 0; sleep 1; done; return 1; }
cg_event() { awk -v k="$3" '$1 == k {print $2}' "/sys/fs/cgroup$(systemctl --user show -p ControlGroup --value "$1")/$2" 2>/dev/null; }
alloc() { podman exec "$1" python3 -c "import time; b = b'x' * ($2 * $MB); time.sleep($3)" >/dev/null 2>&1; }
# inside_alloc <container> <MiB> <seconds>: allocate in a child of the container's main process;
# prints its exit code (-9 = killed by the OOM killer, 0 = fine)
inside_alloc() {
  local ctl="$DDIR/ctl/$1"
  rm -f "$ctl/rc"; echo "$2 $3" > "$ctl/go"
  for ((i = 0; i < ($3 + 20) * 5; i++)); do
    [[ -f "$ctl/rc" ]] && { cat "$ctl/rc"; return; }
    sleep 0.2
  done
  echo timeout
}

# =====================================================================
section "Setup: two trees under one top slice"
# =====================================================================
command -v podman >/dev/null || { fail "podman missing"; summary; }
mkdir -p "$DDIR/build" "$DDIR/bin" "$QDIR" "$UNITDIR"
for c in "${CONTAINERS[@]}"; do mkdir -p "$DDIR/ctl/$c"; done
# The containers' main process: allocates memory on request in a CHILD process, like opencode's
# tools are children of opencode. Request: write "<MiB> <seconds>" to /ctl/go; result: /ctl/rc.
cat > "$DDIR/bin/daemon.py" <<'EOF'
import os, subprocess, sys, time
while True:
    if os.path.exists("/ctl/go"):
        mb, secs = open("/ctl/go").read().split()
        os.unlink("/ctl/go")
        rc = subprocess.call([sys.executable, "-c",
                              f"import time; b = b'x' * ({mb} * 1048576); time.sleep({secs})"])
        with open("/ctl/rc.tmp", "w") as f:
            f.write(str(rc))
        os.rename("/ctl/rc.tmp", "/ctl/rc")
    time.sleep(0.2)
EOF
printf 'FROM docker.io/library/alpine:latest\nRUN apk add --no-cache python3\n' > "$DDIR/build/Containerfile"
podman build -q -t "$IMAGE" "$DDIR/build" >/dev/null 2>&1 && pass "test image built" || { fail "could not build test image"; summary; }

printf '[Slice]\nMemoryMax=400M\nMemorySwapMax=0\n'  > "$UNITDIR/$TOP"
printf '[Slice]\nMemoryMax=256M\nMemorySwapMax=0\n'  > "$UNITDIR/$POOL_A"
printf '[Slice]\nMemoryMax=256M\nMemorySwapMax=0\n'  > "$UNITDIR/$POOL_B"
printf '[Slice]\nMemoryMax=200M\nMemorySwapMax=0\n'  > "$UNITDIR/$C1_SLICE"
printf '[Slice]\nMemoryMax=200M\nMemorySwapMax=0\n'  > "$UNITDIR/$C2_SLICE"

unit() {  # unit <name> <slice> <extra [Unit] lines> <extra [Container] lines> <parent label>
  cat > "$QDIR/$1.container" <<EOF
[Unit]
Description=pool-check $1
$3

[Container]
ContainerName=$1
Image=$IMAGE
Network=none
DropCapability=all
NoNewPrivileges=true
Label=rawrr.id=$1
Label=rawrr.parent=$5
$4
Volume=$DDIR/bin:/hq:ro,z
Volume=$DDIR/ctl/$1:/ctl:z
Exec=python3 /hq/daemon.py

[Service]
Slice=$2
Restart=no
EOF
}
unit "$HEAD_A" "$POOL_A"   ""                                          ""                               "-"
unit "$HEAD_B" "$POOL_B"   ""                                          ""                               "-"
unit "$BOUND"  "$C1_SLICE" "BindsTo=$HEAD_A.service
After=$HEAD_A.service"                                                 "PodmanArgs=--oom-score-adj=500" "$HEAD_A"
unit "$SURV"   "$C2_SLICE" "After=$HEAD_A.service"                     "PodmanArgs=--oom-score-adj=500
Label=rawrr.survive=yes"                                               "$HEAD_A"

systemctl --user daemon-reload
systemctl --user start "$HEAD_A.service" "$HEAD_B.service" \
  && pass "head-a and head-b started (children join after the cross-tree test)" || { fail "heads did not start"; summary; }
for c in "$HEAD_A" "$HEAD_B"; do wait_for 20 active "$c.service" || fail "$c not active"; done
(( FAILS )) && summary

# =====================================================================
section "Two trees under one cap"
# =====================================================================
OOM0="$(cg_event "$TOP" memory.events oom_kill)"; OOM0="${OOM0:-0}"
alloc "$HEAD_A" 200 12 & JA=$!
sleep 4
alloc "$HEAD_B" 200 4; RB=$?
wait "$JA"; RA=$?
OOM1="$(cg_event "$TOP" memory.events oom_kill)"; OOM1="${OOM1:-0}"
info "tree A 200M -> exit $RA, tree B 200M -> exit $RB, top oom_kill $OOM0 -> $OOM1"
(( (RA != 0 || RB != 0) && OOM1 > OOM0 )) \
  && pass "200M + 200M in two different trees > 400M cap: the kernel stepped in (harness.slice works)" \
  || fail "two trees used 400M+ under a 400M cap"

# =====================================================================
section "Inside a full pool, the child goes first"
# =====================================================================
# the cross-tree OOM may have hit a head; start everything fresh for this part
systemctl --user restart "$HEAD_A.service" >/dev/null 2>&1
systemctl --user start "$BOUND.service" "$SURV.service" \
  && pass "bound child and survivor started" || { fail "children did not start"; summary; }
for c in "$HEAD_A" "$BOUND" "$SURV"; do wait_for 20 active "$c.service" || fail "$c not active"; done
sleep 2
ADJ_H="$(podman exec "$HEAD_A" cat /proc/1/oom_score_adj 2>/dev/null)"
ADJ_C="$(podman exec "$BOUND" cat /proc/1/oom_score_adj 2>/dev/null)"
info "oom_score_adj of the main process: head ${ADJ_H:-?}, bound child ${ADJ_C:-?}"
[[ "$ADJ_C" == 500 ]] && pass "--oom-score-adj=500 reaches the child's main process" \
  || fail "the child's main process has oom_score_adj ${ADJ_C:-?}, not 500"

inside_alloc "$HEAD_A" 150 12 > "$DDIR/head.rc" & JH=$!
sleep 4
RC="$(inside_alloc "$BOUND" 150 4)"
wait "$JH"; RH="$(cat "$DDIR/head.rc")"
info "head 150M -> exit $RH, child 150M -> exit $RC (pool 256M; -9 = OOM-killed)"
if [[ "$RC" != 0 && "$RH" == 0 ]]; then
  pass "the kernel killed the child and spared the head"
elif [[ "$RH" != 0 ]]; then
  fail "the head was killed although the child has oom_score_adj 500"
else
  fail "neither was killed inside a 256M pool"
fi

# =====================================================================
section "Head crash: bound child stops, survivor becomes an orphan"
# =====================================================================
for c in "$HEAD_A" "$BOUND" "$SURV"; do
  active "$c.service" || systemctl --user start "$c.service" >/dev/null 2>&1
  wait_for 20 active "$c.service" || fail "$c not active before the crash test"
done
podman kill "$HEAD_A" >/dev/null 2>&1
wait_for 20 bash -c "! systemctl --user is-active --quiet $HEAD_A.service" && pass "head-a crashed (simulated with podman kill)"
wait_for 20 bash -c "! systemctl --user is-active --quiet $BOUND.service" \
  && pass "the bound child stopped with its head (BindsTo)" || fail "the bound child kept running without its head"
sleep 2
active "$SURV.service" && pass "the survivor keeps running (survive-without-parent)" || fail "the survivor stopped too"

echo "  ${B}what 'rawrr ls' would show${N}"
podman ps -a --filter "label=rawrr.id" --format '{{.Names}}|{{index .Labels "rawrr.parent"}}|{{.State}}' 2>/dev/null |
  grep "^$ID" | while IFS='|' read -r name parent state; do
  flag=""
  if [[ -n "$parent" && "$parent" != "-" ]] && ! systemctl --user is-active --quiet "$parent.service"; then
    [[ "$state" == running ]] && flag="  <- ORPHAN (parent $parent is gone)"
  fi
  info "$name  $state$flag"
done

# =====================================================================
section "Kill switch: stopping the pool stops the survivor too"
# =====================================================================
systemctl --user stop "$POOL_A"
wait_for 20 bash -c "! systemctl --user is-active --quiet $SURV.service" \
  && pass "stopping tree A's pool stopped the survivor as well" || fail "the survivor outlived its pool"
active "$HEAD_B.service" && pass "tree B was not affected" || fail "tree B stopped too"

summary
