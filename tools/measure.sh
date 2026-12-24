#!/bin/bash
# Samples CPU (% of a core) and memory of Lidfall's processes, WindowServer and replayd every half second, for the live
# session.
#   tools/measure.sh <process name> <seconds> [label]     e.g.  tools/measure.sh Lidfall 30 ghost-live
# Prints a summary: mean and peak CPU for each, and peak memory. Fold the lid while it runs. Read only: it never touches
# the processes it watches.
# Lidfall's processes all share one name, so they're told apart by their arguments: the agent, its settings window
# (--panel), and the short-lived helpers (--update, --warm). (Before 2026-12-24 they were added together, which made the
# settings panel's preview rendering look like the agent's: 762 MB and 98% of a core.)
set -uo pipefail
name="${1:?process name}"; secs="${2:-30}"; label="${3:-$name}"
out=$(mktemp)
end=$((SECONDS + secs))
while [ $SECONDS -lt $end ]; do
  ps -axo pid=,%cpu=,rss=,args= | awk -v n="$name" -v t="$SECONDS" '
    { exe = $4; sub(".*/", "", exe); role = exe
      if (exe == n) { role = n; if ($0 ~ / --panel/) role = n "-settings"; else if ($0 ~ / --(update|warm|check)/) role = n "-helper" }
      if (exe == n || exe == "WindowServer" || exe == "replayd") printf "%s %s %s %s\n", t, role, $2, $3 / 1024 }' >> "$out"
  sleep 0.5
done
awk -v label="$label" '
  { cpu[$2] += $3; k[$2]++; if ($3 > peak[$2]) peak[$2] = $3; if ($4 > mem[$2]) mem[$2] = $4 }
  END { printf "%s: ", label
        for (p in cpu) printf "%s %.1f%% mean, %.1f%% peak, %.0f MB peak (rss); ", p, cpu[p] / k[p], peak[p], mem[p]
        printf "\n" }' "$out"
rm -f "$out"
