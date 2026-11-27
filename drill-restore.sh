#!/usr/bin/env bash
# Task 4 drill: DELETE FROM notes without WHERE, restore the newest dump, repoint, measure RTO/RPO.
# Repoint strategy: restore into app_restored, then swap names (app -> app_broken, app_restored -> app).
set -u; cd "$(dirname "$0")"
E=evidence/t4
ts() { date -u +%T.%N | cut -c1-12; }
psqlp() { docker compose exec -T "$(cat config/db_host)" psql -U postgres -qtA "$@"; }

echo "EXPECTED: RPO <= 2 min of rows (dump interval), RTO ~1 min (restore of a small dump + rename)" | tee $E-steps.txt
BEFORE=$(psqlp -d app -c 'select count(*) from notes'); MAXID=$(psqlp -d app -c 'select max(id) from notes')
echo "$(ts) rows before DELETE: $BEFORE (max id $MAXID)" | tee -a $E-steps.txt
DEL=$(ts)
psqlp -d app -c "DELETE FROM notes" >/dev/null
echo "$DEL UTC DELETE FROM notes;  rows now: $(psqlp -d app -c 'select count(*) from notes')" | tee -a $E-steps.txt
sleep 2
DUMP=$(ls -1t backups/app-*.dump | head -1)
echo "$(ts) newest dump: $DUMP (restore point = its timestamp)" | tee -a $E-steps.txt
psqlp -c "DROP DATABASE IF EXISTS app_restored" >/dev/null
psqlp -c "CREATE DATABASE app_restored" >/dev/null
docker compose exec -T "$(cat config/db_host)" pg_restore -U postgres -d app_restored --no-owner < "$DUMP"
psqlp -d app_restored -c "GRANT ALL ON ALL TABLES IN SCHEMA public TO app; GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO app; ALTER TABLE notes OWNER TO app; ALTER SEQUENCE notes_id_seq OWNER TO app" >/dev/null
RESTORED=$(psqlp -d app_restored -c 'select count(*) from notes')
echo "$(ts) restored into app_restored: $RESTORED rows (max id $(psqlp -d app_restored -c 'select max(id) from notes'))" | tee -a $E-steps.txt
# Fix found in the first drill: keep the sequence ahead of every id ever handed out (no id reuse).
LAST=$(psqlp -d app -c "SELECT last_value FROM notes_id_seq")
psqlp -d app_restored -c "SELECT setval('notes_id_seq', $LAST + 1000)" >/dev/null
psqlp -c "ALTER DATABASE app ALLOW_CONNECTIONS false" >/dev/null
psqlp -c "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE datname='app' AND pid<>pg_backend_pid()" >/dev/null
psqlp -c "ALTER DATABASE app RENAME TO app_broken" >/dev/null
psqlp -c "ALTER DATABASE app_restored RENAME TO app" >/dev/null
echo "$(ts) swapped: app -> app_broken, app_restored -> app" | tee -a $E-steps.txt
until curl -s -m 1 http://localhost:8081/ | grep -q 'db=ok notes=[1-9]'; do sleep 0.2; done
echo "$(ts) users see the data again: $(curl -s localhost:8081/)" | tee -a $E-steps.txt
sleep 3
docker compose logs writer --no-log-prefix > $E-writer.log
echo "$(ts) rows now in app: $(psqlp -d app -c 'select count(*) from notes')  max id: $(psqlp -d app -c 'select max(id) from notes')" | tee -a $E-steps.txt
echo "rows lost (before DELETE - in dump): $((BEFORE - RESTORED))" | tee -a $E-steps.txt
echo "rows written after the DELETE, stranded in app_broken: $(psqlp -d app_broken -c 'select count(*) from notes')" | tee -a $E-steps.txt
