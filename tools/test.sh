#!/bin/bash
# The test suite: every check in Sources/Check*.swift that needs nobody (no lid moved, no permission, nothing on your
# screen), run on both builds there are: a release build, as it ships (RELEASE=1), and a development build.
#   tools/test.sh             both builds
#   tools/test.sh --dev       the development build only (--release: the release build only)
#   tools/test.sh --list      says what would run, and runs nothing
#   tools/test.sh --only resident,folds   just those checks
#   tools/test.sh --release-gate          as tools/release-local.sh runs it: only correctness can fail (see WARN)
# A FAIL line or a non-zero exit from any check fails the suite. SKIP lines don't: without a Metal device or a lid
# sensor (a CI runner's virtual machine, an iMac) what needs one is skipped. WARN lines don't either: a timing, CPU or
# GPU gate (resident and folds CPU, the effects' 1 ms, the window's frame pacing and GPU) missed where it isn't a gate,
# in a --release-gate run, on a loaded Mac (1-minute load over half the cores) or in Low Power Mode, with the value and
# the load. On a quiet Mac a development run keeps them hard. Answers a check waits for get 4 times as long there too.
# So a release can be made anywhere: on battery, in Low Power Mode, while the Mac does other work.
# addon, resident, folds and panel start test copies of the agent (`-addonID test…`): settings of their own, no icon,
# no window on screen; resident and folds read the real lid sensor, passively. folds draws real folds into an overlay
# far outside every display, from a pretend stream (no Screen Recording, nothing captured).
# A release build can't run the second half of the update test (a signed test release fetched, staged and installed on
# copies): it ignores the LIDFALL_UPDATE_* variables by design. There `update` checks signatures, and that it ignores them.
# Not here (they need you at the Mac): real lid motion, Screen Recording, overlays on the real screen. LIVE-SESSION.md.
# The release build is tested from a copy in a scratch folder, so build/Lidfall.app ends as the development build.
# Builds run under nice.
set -uo pipefail
cd "$(dirname "$0")/.."

list=false; flavours="release dev"; only=""; gate=""
while [ $# -gt 0 ]; do
  case $1 in
    --list) list=true ;;
    --dev) flavours="dev" ;;
    --release) flavours="release" ;;
    --only) shift; only="${1:-}" ;;
    --release-gate) gate=1 ;;
    *) echo "usage: tools/test.sh [--dev | --release] [--only check,check] [--release-gate] [--list]"; exit 2 ;;
  esac
  shift
done

checks=(manifest motion sensor effects passthrough addon shots update resident folds panel preview scene previewcost panelmem liddrag embed)
if [ -n "$only" ]; then IFS=, read -r -a checks <<<"$only"; fi

if $list; then
  for f in $flavours; do echo "$f: ${checks[*]}"; done
  exit 0
fi

if [ -n "$gate" ]; then export LIDFALL_CHECK_RELEASE=1; echo "• release gate: timing, CPU and GPU gates warn and never fail"; fi
T=$(mktemp -d "${TMPDIR:-/tmp}/lidfall-test.XXXXXX")
trap 'rm -rf "$T"' EXIT

# builds with no warnings, or stops here
build() {
  local out
  if ! out=$( if [ "$1" = release ]; then export RELEASE=1; else unset RELEASE; fi; nice -n 10 ./build.sh 2>&1 ); then
    echo "$out"; echo "✗ the $1 build failed"; exit 1
  fi
  if grep -q "warning:" <<<"$out"; then grep "warning:" <<<"$out"; echo "✗ the $1 build has warnings"; exit 1; fi
  echo "✓ $1 build, no warnings"
}
for f in $flavours; do
  build "$f"
  if [ "$f" = release ] && [ "$flavours" != release ]; then mkdir "$T/release-app" && ditto build/Lidfall.app "$T/release-app/Lidfall.app" || exit 1; fi
done

# what each check is given, and the file a drawing check must leave
run() {   # flavour app name work
  case $3 in
    update)
      if [ "$1" = dev ]; then tools/update-test.sh
      else LIDFALL_UPDATE_FEED="file://$4/update.json" LIDFALL_UPDATE_TESTKEY=test nice -n 10 "$2" --check update; fi ;;
    effects) nice -n 10 "$2" --check effects "$4/effects.png" ;;
    shots) nice -n 10 "$2" --check shots "$4/shots" ;;
    preview) nice -n 10 "$2" --check preview "$4/preview.jpg" ;;
    scene) nice -n 10 "$2" --check scene "$4/scene" ;;
    *) nice -n 10 "$2" --check "$3" ;;
  esac
}
makes() {
  case $2 in
    effects) echo "$1/effects.png" ;; shots) echo "$1/shots/index.html" ;; preview) echo "$1/preview.jpg" ;; scene) echo "$1/scene/strip-ghost.png" ;;
  esac
}
count() { grep -Ec "$1" "$2" || true; }

failed=(); warned=()
for f in $flavours; do
  app=build/Lidfall.app/Contents/MacOS/Lidfall
  [ "$f" = release ] && [ "$flavours" != release ] && app="$T/release-app/Lidfall.app/Contents/MacOS/Lidfall"
  W="$T/$f"; mkdir -p "$W"
  echo "$f build:"
  i=0
  for c in "${checks[@]}"; do
    log="$W/$c.log" start=$SECONDS
    run "$f" "$app" "$c" "$W" >"$log" 2>&1; rc=$?
    took=$((SECONDS - start))
    pass=$(count '^PASS' "$log"); fail=$(count '(^|[^[:alpha:]])FAIL([^[:alpha:]]|$)' "$log"); skip=$(count '^SKIP' "$log"); warn=$(count '^WARN' "$log")
    out=$(makes "$W" "$c")
    if [ "$rc" -ne 0 ] || [ "$fail" -gt 0 ]; then
      cell="FAIL $fail/$((pass + fail))"; [ "$fail" -eq 0 ] && cell="FAIL exit $rc"
    elif [ -n "$out" ] && [ "$skip" -eq 0 ] && [ ! -s "$out" ]; then cell="FAIL no picture"
    elif [ "$pass" -eq 0 ] && [ "$skip" -gt 0 ]; then cell="skip"
    elif [ "$pass" -gt 0 ] || [ "$warn" -gt 0 ]; then cell="pass $pass"; [ "$skip" -gt 0 ] && cell="$cell, $skip skip"; [ "$warn" -gt 0 ] && cell="$cell, $warn warn"
    else cell="drew"
    fi
    while IFS= read -r w; do warned+=("$c ($f): ${w#WARN  }"); done < <(grep '^WARN' "$log")
    printf '  %-12s %-16s %3d s\n' "$c" "$cell" "$took"
    if [ "${cell%% *}" = FAIL ]; then
      failed+=("$c ($f)")
      tail -n 40 "$log" | sed 's/^/      | /'
    fi
    if [ -n "${KEEP:-}" ]; then mkdir -p "$KEEP/$f" && cp -R "$log" "$KEEP/$f/" && [ -n "$out" ] && cp -R "$W/$( [ "$c" = shots ] && echo shots || basename "$out")" "$KEEP/$f/" 2>/dev/null; fi
    eval "cell_${f}_$i=\"\$cell\" took_${f}_$i=$took"
    i=$((i + 1))
  done
done

# the table
echo
printf '%-13s' check; for f in $flavours; do printf '%-26s' "$f"; done; echo
i=0
for c in "${checks[@]}"; do
  printf '%-13s' "$c"
  for f in $flavours; do eval "printf '%-17s%3d s    ' \"\$cell_${f}_$i\" \"\$took_${f}_$i\""; done
  echo
  i=$((i + 1))
done
echo
if [ ${#warned[@]} -gt 0 ]; then
  echo "⚠ ${#warned[@]} timing gate(s) missed, not failing here:"
  for w in "${warned[@]}"; do echo "  $w"; done
  echo
fi
if [ ${#failed[@]} -gt 0 ]; then
  echo "✗ ${#failed[@]} failed: ${failed[*]}"
  exit 1
fi
echo "✓ every check passes ($(echo $flavours | sed 's/ / and /') build$([ "$flavours" = "release dev" ] && echo s))"
