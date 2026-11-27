#!/usr/bin/env bash
# Automatic failover: 3 failed checks of the primary in a row = promote the replica.
cd "$(dirname "$0")"
ts() { date +%T.%N | cut -c1-12; }
fails=0
echo "$(ts) watching db-primary"
while true; do
  if docker compose exec -T db-replica pg_isready -h db-primary -t 1 -q; then
    fails=0
  else
    fails=$((fails + 1))
    echo "$(ts) primary check failed ($fails/3)"
  fi
  if [ "$fails" -ge 3 ]; then
    # Fencing: make sure the old primary cannot come back and accept writes (split brain).
    docker compose stop -t 0 db-primary >/dev/null 2>&1
    echo "$(ts) fenced: db-primary stopped"
    docker compose exec -T db-replica psql -U postgres -qtAc "SELECT pg_promote(wait => true, wait_seconds => 30)" >/dev/null
    echo "$(ts) promoted db-replica (pg_is_in_recovery=$(docker compose exec -T db-replica psql -U postgres -qtAc 'select pg_is_in_recovery()'))"
    printf 'db-replica\n' > config/db_host       # '>' rewrites the same inode: the bind mount sees it at once
    echo "$(ts) repointed config/db_host -> $(cat config/db_host)"
    until curl -s -m 1 http://localhost:8081/ | grep -q 'db=ok'; do sleep 0.2; done
    echo "$(ts) first db=ok through the load balancer"
    break
  fi
  sleep 1
done
