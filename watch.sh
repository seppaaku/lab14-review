#!/usr/bin/env bash
# Poll the shop 5x per second; print every change and a summary on Ctrl-C.
URL=${1:-http://localhost:8081/}
ok=0; bad=0; last=""; first_bad=""; last_bad=""
summary() { echo; echo "SUMMARY ok=$ok failed=$bad first_failure=${first_bad:--} last_failure=${last_bad:--}"; exit 0; }
trap summary INT TERM
while true; do
  t=$(date +%T.%N | cut -c1-12)
  out=$(curl -s -m 1 -w ' HTTP%{http_code}' "$URL" 2>/dev/null)
  if [[ "$out" == *HTTP200 && "$out" == *db=ok* ]]; then ok=$((ok+1)); state="OK   $(echo "$out" | grep -o 'zone=[a-z]') db=ok"
  else bad=$((bad+1)); [ -z "$first_bad" ] && first_bad=$t; last_bad=$t
       state="FAIL $(echo "$out" | grep -o 'zone=[a-z]\|db=DOWN\|HTTP[0-9]*$' | tr '\n' ' ')"; fi
  key=${state%% *}${state##* }          # OK/FAIL + db state, zone ignored
  [ "$key" != "$last" ] && echo "$t $state" && last=$key
  sleep 0.2
done
