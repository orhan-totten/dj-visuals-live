#!/usr/bin/env bash
# Launch Codex agents for On One Visuals.
#   scripts/launch-codex.sh phase0      -> foundation agent on main (run first, waits until done)
#   scripts/launch-codex.sh phase1      -> 8 parallel agents, one git worktree + branch each
#   scripts/launch-codex.sh phase2      -> integration agent on branch 'integration'
#   scripts/launch-codex.sh status      -> show running agents and last messages
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WT_ROOT="${WT_ROOT:-$HOME/Developer/OnOneVisuals-worktrees}"   # outside OneDrive on purpose
LOGS="$WT_ROOT/_logs"
mkdir -p "$WT_ROOT" "$LOGS"

CODEX_FLAGS=(
  -s workspace-write
  -c sandbox_workspace_write.network_access=true
  -c approval_policy=\"never\"
  --add-dir "$REPO/.git"
  --add-dir "$HOME/Library/Caches/org.swift.swiftpm"
  --add-dir "$HOME/Library/Developer/Xcode/DerivedData"
  --add-dir "$HOME/Library/org.swift.swiftpm"
)

run_agent() {  # name dir brief
  local name="$1" dir="$2" brief="$3"
  echo "→ starting $name in $dir"
  ( cd "$dir" && codex exec "${CODEX_FLAGS[@]}" -C "$dir" \
      -o "$LOGS/$name.last.md" - < "$REPO/docs/handoff/$brief" \
      > "$LOGS/$name.log" 2>&1; echo "exit=$?" >> "$LOGS/$name.log" ) &
  echo $! > "$LOGS/$name.pid"
}

case "${1:-}" in
  phase0)
    run_agent foundation "$REPO" P0.md
    wait
    tail -n 5 "$LOGS/foundation.log"
    ;;
  phase1)
    for pair in w1-audio:W1.md w2-serato:W2.md w3-render:W3.md w4a-scenes-assets:W4a.md \
                w4b-scenes-gen:W4b.md w5-assets:W5.md w6-control:W6.md w7-ui:W7.md; do
      b="${pair%%:*}"; brief="${pair#*:}"
      d="$WT_ROOT/$b"
      [ -d "$d" ] || git -C "$REPO" worktree add -b "ws/$b" "$d" main
      run_agent "$b" "$d" "$brief"
    done
    echo "8 agents started. Logs: $LOGS"
    wait
    echo "all phase 1 agents finished"
    ;;
  phase2)
    d="$WT_ROOT/integration"
    [ -d "$d" ] || git -C "$REPO" worktree add "$d" integration
    run_agent integration "$d" P2.md
    ;;
  status)
    for p in "$LOGS"/*.pid; do
      [ -e "$p" ] || continue
      n=$(basename "$p" .pid); pid=$(cat "$p")
      if kill -0 "$pid" 2>/dev/null; then s=running; else s="done ($(grep -o 'exit=[0-9]*' "$LOGS/$n.log" | tail -1))"; fi
      printf '%-22s %s\n' "$n" "$s"
    done
    ;;
  *) echo "usage: $0 phase0|phase1|phase2|status"; exit 1;;
esac
