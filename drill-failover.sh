#!/usr/bin/env bash
# One Task 3 run: reset, let the writer work, kill the primary with failover.sh running, measure RTO/RPO.
set -u; cd "$(dirname "$0")"; RUN=$1; E=evidence/t3-run$RUN
ts() { date +%T.%N | cut -c1-12; }
docker compose down -v >/dev/null 2>&1; printf 'db-primary\n' > config/db_host
docker compose up -d >/dev/null 2>&1; sleep 20
./watch.sh > $E-watch.txt & W=$!
./failover.sh > $E-failover.txt & F=$!
sleep 5
echo "EXPECTED: RTO ~5 s (3 checks x 1 s + promote), RPO 0-1 rows (async replica, but same host)" > $E-steps.txt
echo "$(ts) docker compose kill db-primary" >> $E-steps.txt; docker compose kill db-primary >/dev/null 2>&1
wait $F; sleep 4; kill -TERM $W; wait $W 2>/dev/null
docker compose logs writer --no-log-prefix > $E-writer.log
grep -o 'wrote id=[0-9]*' $E-writer.log | cut -d= -f2 | sort -n > $E-written.txt
docker compose exec -T db-replica psql -U postgres -d app -qtAc "select id from notes order by id" | sort -n > $E-present.txt
LOST=$(comm -23 $E-written.txt $E-present.txt)
{ echo "rows reported written by writer: $(wc -l < $E-written.txt)"
  echo "rows present on new primary:     $(wc -l < $E-present.txt)"
  echo "RPO (written but missing):       $(echo -n "$LOST" | grep -c .) ${LOST:+ids: $(echo $LOST)}"
  echo "writer failures:"; grep -c 'write FAILED' $E-writer.log
  grep 'connected to' $E-writer.log | tail -1
} > $E-rpo.txt
cat $E-steps.txt $E-failover.txt $E-rpo.txt; tail -4 $E-watch.txt
