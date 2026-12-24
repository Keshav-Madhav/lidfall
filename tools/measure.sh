#!/bin/bash
# Samples CPU (% of a core) and memory of a process, WindowServer and replayd every half second, for the live session.
#   tools/measure.sh <process name> <seconds> [label]     e.g.  tools/measure.sh Lidfall 30 ghost-live
# Prints one line a second and a summary: mean and peak CPU for each, and the process's peak memory. Fold the lid
# while it runs. Read only: it never touches the processes it watches.
set -uo pipefail
name="${1:?process name}"; secs="${2:-30}"; label="${3:-$name}"
out=$(mktemp)
end=$((SECONDS + secs))
while [ $SECONDS -lt $end ]; do
  ps -axo pid=,%cpu=,rss=,comm= | awk -v n="$name" -v t="$SECONDS" '
    { c=$4; sub(".*/", "", c) }
    c == n || c == "WindowServer" || c == "replayd" { printf "%s %s %s %s\n", t, c, $2, $3/1024 }' >> "$out"
  sleep 0.5
done
awk -v n="$name" -v label="$label" '
  { cpu[$2] += $3; k[$2]++; if ($3 > peak[$2]) peak[$2] = $3; if ($2 == n && $4 > mem) mem = $4 }
  END { printf "%s: ", label
        for (p in cpu) printf "%s %.1f%% mean, %.1f%% peak; ", p, cpu[p] / k[p], peak[p]
        printf "%s peak memory %.0f MB (rss)\n", n, mem }' "$out"
rm -f "$out"
