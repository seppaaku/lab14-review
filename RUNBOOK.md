# RUNBOOK — lab14ha (Local variant)

Anyone on call can run this. No step depends on one person's shell history.

## 0. Is the shop healthy?

```bash
cd lab14-review
./watch.sh                                   # every line should be "OK zone=? db=ok"
docker compose ps                            # lb, web-a/b/c, writer, backup, db-primary, db-replica
cat config/db_host                           # which database the app uses right now
docker compose exec -T "$(cat config/db_host)" psql -U postgres -tAc "select pg_is_in_recovery()"   # f = primary
docker compose exec -T "$(cat config/db_host)" psql -U postgres -tAc "select client_addr,state from pg_stat_replication"
./audit.sh                                   # all PASS, exit 0
```

## 1. Database primary dies

### What happens automatically

`failover.sh` must be running (start it after every deploy / reset: `./failover.sh &`).

1. It checks `db-primary` once per second (`pg_isready` from the replica).
2. After **3 failed checks in a row** it:
   - **fences** the old primary (`docker compose stop db-primary`), so it can't come back and take writes (split brain);
   - promotes the replica (`pg_promote`);
   - writes `db-replica` into `config/db_host` (web zones read it on every request, the writer on every reconnect);
   - waits for the first `db=ok` through the load balancer and prints the time of every step.

Measured: RTO ≈ 3.5 s, RPO = 0 rows in both drills (see REPORT.md, Task 3).

### What a human must still do

The system now runs on **one** database with **no replica**. Rebuild redundancy the same day:

```bash
# 1. the old primary's data is stale; never start it as a primary again
docker compose rm -sf db-primary
docker volume rm lab14ha_pgprimary
# 2. simplest safe path: swap roles in compose (db-replica is now the primary),
#    or make the old primary a new replica of db-replica with pg_basebackup
#    (same as db/replica-entrypoint.sh, with -h db-replica)
# 3. restart failover.sh with the roles swapped
```

### How to check that it worked

```bash
cat config/db_host                                            # db-replica
docker compose exec -T db-replica psql -U postgres -tAc "select pg_is_in_recovery()"   # f
curl -s localhost:8081/                                       # db=ok dbhost=db-replica
docker compose logs writer --tail 3                           # "wrote id=..." again
```

## 2. One zone (web container) dies

Nothing to do. HAProxy marks it DOWN in ~1 s (`inter 500ms fall 2`) and retries the request on
another zone (`retries 3`, `option redispatch 1`, `timeout connect 200ms`). Three zones:
losing any one leaves 2 servers = the peak need.

Check: `docker compose ps`, then `docker compose start web-X`. If it doesn't stay up: `docker compose logs web-X`.

## 3. Data deleted / corrupted (DELETE without WHERE)

A replica does **not** help: it copies the DELETE within milliseconds. Restore from a dump.

```bash
date -u                                      # write the time of the incident down FIRST
ls -lt backups/                              # newest dump = restore point (every 2 min, last 5 kept)
./drill-restore.sh                           # or the steps by hand:
H=$(cat config/db_host)
docker compose exec -T $H psql -U postgres -c "CREATE DATABASE app_restored"
docker compose exec -T $H pg_restore -U postgres -d app_restored --no-owner < backups/<newest>.dump
docker compose exec -T $H psql -U postgres -d app_restored -c "ALTER TABLE notes OWNER TO app; ALTER SEQUENCE notes_id_seq OWNER TO app"
# don't let new rows reuse the ids of lost rows (found in the Task 4 drill):
LAST=$(docker compose exec -T $H psql -U postgres -d app -tAc "SELECT last_value FROM notes_id_seq")
docker compose exec -T $H psql -U postgres -d app_restored -c "SELECT setval('notes_id_seq', $LAST + 1000)"
docker compose exec -T $H psql -U postgres -c "ALTER DATABASE app ALLOW_CONNECTIONS false"
docker compose exec -T $H psql -U postgres -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='app'"
docker compose exec -T $H psql -U postgres -c "ALTER DATABASE app RENAME TO app_broken"
docker compose exec -T $H psql -U postgres -c "ALTER DATABASE app_restored RENAME TO app"
```

Check: `curl -s localhost:8081/` shows `db=ok notes=<N>` with N close to the count before the incident.
Then decide with the business whether rows written after the restore point (they are in
`app_broken`) must be copied back. Drop `app_broken` only after that decision.

## 4. A password leaked (Git, env var, chat)

Removing it is not enough — rotate it.

```bash
NEW=$(openssl rand -hex 16)
docker compose exec -T "$(cat config/db_host)" psql -U postgres -qc "ALTER ROLE app PASSWORD '$NEW'"
printf '%s\n' "$NEW" > secrets/app_db_password.txt; unset NEW   # same inode: containers see it at once
docker compose restart writer                                    # the writer reads the password only at start-up
./audit.sh
```

Do the two steps in one command: the web zones show `db=DOWN` for exactly the gap between them
(measured: 3.0 s with a 3 s gap). Never open secrets/ in an editor that replaces the file
(breaks the bind mount). For `replicator`, also run `ALTER SYSTEM SET primary_conninfo` on the replica.
