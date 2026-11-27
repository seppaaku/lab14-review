#!/usr/bin/env bash
# Security audit of the lab14ha stack. Exit 1 = at least one check failed.
set -uo pipefail
cd "$(dirname "$0")"
fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS   $1"; else echo "FAIL   $1 (got: $2)"; fail=1; fi; }

check "db-primary publishes no port" "$(docker inspect $(docker compose ps -q db-primary) \
  --format '{{json .HostConfig.PortBindings}}')" "{}"
check "no PASSWORD= in any container's environment" "$(docker inspect $(docker compose ps -q) \
  --format '{{json .Config.Env}}' | grep -o '[A-Z_]*PASSWORD=[^",]*' | grep -vc '_FILE=')" 0
for s in web-a web-b web-c writer; do
  [ -n "$(docker compose ps -q $s 2>/dev/null)" ] || continue
  check "$s does not run as root" "$(docker compose exec -T $s id -u)" 1000
done
check "nothing under secrets/ or .env is tracked by git" \
  "$( (git ls-files -- secrets/ .env 2>/dev/null) | wc -l)" 0
check ".env and secrets/ never appear in git log --all" \
  "$( (git log --all --oneline -- .env secrets/ 2>/dev/null) | wc -l)" 0
check "no compose.override.yaml silently merged" "$( [ -e compose.override.yaml ] && echo present || echo absent)" absent
exit $fail
