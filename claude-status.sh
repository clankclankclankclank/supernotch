#!/bin/bash
# Explicit opt-in only. Install alongside the profile's settings.json.
set -eu
umask 077
dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
if [[ "$0" == */supernotch-status.sh ]]; then dir=$(dirname "$0"); fi
file="$dir/supernotch-usage.json"
tmp=$(mktemp "$file.XXXXXX")
trap 'rm -f "$tmp"' EXIT
prev=/dev/null
if [[ -s "$file" ]]; then prev="$file"; fi
/usr/bin/jq -c --slurpfile previous "$prev" '
  (.rate_limits // {}) | {five_hour,seven_day} | with_entries(
    select((.value.used_percentage | type) == "number" and (.value.resets_at | type) == "number"
      and .value.used_percentage>=0 and .value.used_percentage<=100 and .value.resets_at>now)
    | .key as $k | ($previous[0][$k] // {}) as $old
    | .value = {used_percentage:.value.used_percentage,resets_at:.value.resets_at,
        observed:(if .value.used_percentage==$old.used_percentage and .value.resets_at==$old.resets_at then ($old.observed // now) else now end)}
  ) | . as $fresh | ($previous[0] // {} | with_entries(select(.value.resets_at>now))) + $fresh' > "$tmp"
if [[ -s "$tmp" ]]; then
  if ! cmp -s "$tmp" "$file"; then mv "$tmp" "$file"; fi
  /usr/bin/jq -r '[to_entries[] | select(.value.resets_at>now) | (if .key=="five_hour" then "5h" else "Week" end) + " " + (.value.used_percentage|tostring) + "%"] | join(" · ")' "$file"
fi
