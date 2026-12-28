#!/bin/bash
# Usage: summary.sh ../results/NAME
# The times count successful samples only: a refused connection fails in milliseconds.
set -euo pipefail
[ $# -eq 1 ] || { sed -n '2s/^# //p' "$0" >&2; exit 1; }

# An outage lasts from its first failed sample to the next good one
failures() {
  sort -s -t, -k1,1 "$1" | TZ=UTC awk -F, -v good="$2" '
    function seconds(time) { gsub(/[-:TZ]/, " ", time); return mktime(time) }
    function close_outage(until) {
      if (failing && until - since > longest) longest = until - since
      failing = 0
    }
    $3 == good { close_outage(seconds($1)); next }
    { failed++; if (!failing) since = seconds($1); failing = 1; last = seconds($1) + $2 / 1000 }
    END { close_outage(last); printf "%d %.2f %.0f", failed, 100 * failed / NR, longest }'
}

report() {
  local file=$dir/$1.csv ms count failed percent longest
  [ -s "$file" ] || { printf '%-9s no samples\n' "$1"; return; }
  mapfile -t ms < <(awk -F, -v good="$2" '$3 == good { print $2 }' "$file" | sort -n)
  count=${#ms[@]}
  ((count > 0)) || ms=(-) count=1
  read -r failed percent longest <<< "$(failures "$file" "$2")"
  printf '%-9s %8d %7d %7s %7s %7s %7s %10d\n' "$1" "$(wc -l < "$file")" "$failed" "$percent" \
    "${ms[(count * 50 + 99) / 100 - 1]}" "${ms[(count * 99 + 99) / 100 - 1]}" "${ms[-1]}" "$longest"
}

dir=$1
printf '%-9s %8s %7s %7s %7s %7s %7s %10s\n' probe samples failed % p50_ms p99_ms max_ms longest_s
report kubectl 0
report http 200
report schedule scheduled
report dns NOERROR
