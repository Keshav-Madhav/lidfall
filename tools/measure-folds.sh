#!/bin/bash
# Real folds, measured: what the running Lidfall agent costs while you fold the lid, for a live session.
#   tools/measure-folds.sh [seconds] [label]          e.g.  tools/measure-folds.sh 60 live-3
# Runs tools/measure.sh for that long (CPU and memory of the agent, its window and helpers, WindowServer and replayd,
# every half second), then prints the agent's lifetime peak footprint as vmmap counts it (start the agent fresh first,
# or the peak includes everything before), its footprint now, and the folds the agent logged meanwhile (with
# `defaults write app.lidfall stats -bool YES`). Read only: it never touches the agent.
set -uo pipefail
cd "$(dirname "$0")/.."
secs="${1:-60}"; label="${2:-folds}"
agent() { ps -axo pid=,args= | awk '$2 ~ /\/Lidfall\.app\/Contents\/MacOS\/Lidfall$/ && $0 !~ / --(panel|update|warm|check)/ { print $1; exit }'; }
pid=$(agent)
[ -z "$pid" ] && { echo "Lidfall isn't running"; exit 1; }
log=~/Library/Logs/Lidfall.log
before=$( [ -f "$log" ] && wc -l < "$log" || echo 0 )
echo "measuring the agent (pid $pid) for $secs s: fold now"
tools/measure.sh Lidfall "$secs" "$label"
vmmap --summary "$pid" 2>/dev/null | grep -E "^Physical footprint" | sed 's/^/agent /'
[ -f "$log" ] && tail -n +"$((before + 1))" "$log"
