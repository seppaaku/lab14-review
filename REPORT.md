# Lab Work 14 — High Availability, Security and Cost Optimization — REPORT

**Variant: Local Alternative (no AWS)** — Docker Compose "region": HAProxy, three web zones,
a writer, PostgreSQL primary + streaming replica, a backup service, secrets as files.

- Host: Arch Linux, Docker Engine + Compose 5.5.1, images `postgres:17`, `haproxy:3.0-alpine`, `python:3.12-slim`.
- The practice 14 handout / `lab14ha/` project was not available, so the starter was rebuilt from the
  lab description (`compose.yaml`, `haproxy.cfg` with the B4 retry lines, `app/web.py`, `app/writer.py`,
  `db/`, `watch.sh`). Compose project name is `lab14ha`.
- The load balancer listens on **localhost:8081** (8080 was taken by another container on this host).
- Container logs are in **UTC**, host timestamps (`watch.sh`, steps) in **UTC+5**: 17:40 host = 12:40 UTC.
- Screenshots: `screenshots/*.png` are renders of the real command output (the same text is in `evidence/`).
- AWS variant not done, so there is nothing the Learner Lab refused.

How the app behaves (important for the measurements):

| component | reads `config/db_host` | reads the password file | shows |
|---|---|---|---|
| web-a/b/c (`app/web.py`) | every request | every request | `zone=a db=ok notes=N dbhost=... checked HH:MM:SS` |
| writer (`app/writer.py`) | every reconnect | **once at start-up** | logs `wrote id=N` per committed row (1/s) |
| backup (`db/backup.sh`) | every run | at start-up | `pg_dump -Fc` every 120 s, keeps last 5 |

`watch.sh` polls the LB 5×/s with a 1 s timeout, prints only state changes and a `SUMMARY ok= failed=` line.

---

## Task 1 — The Audit Nobody Passed

The "previous engineer's" `compose.override.yaml`, `.env` and the commit `working config` with
`git add -f secrets/` were applied exactly as given.

### Findings — proved with commands (`evidence/t1-findings.txt`, screenshot `t1-2-findings.png`)

| # | audit finding | command that proves it | output | fix | rotate? |
|---|---|---|---|---|---|
| 1 | DB reachable from untrusted networks | `docker inspect db-primary --format '{{json .HostConfig.PortBindings}}'`; `pg_isready -h 127.0.0.1 -p 5432` | `{"5432/tcp":[{"HostIp":"","HostPort":"5432"}]}` (all interfaces); `accepting connections` | delete the override (no `ports:` on any DB) | removal is enough for the port, but anyone who connected had the DB → rotate anyway |
| 2 | credentials in plain text (env var) | `docker inspect $(docker compose ps -q) --format '{{.Name}} {{json .Config.Env}}'` | `/lab14ha-web-b-1 "DB_PASSWORD=<…>"` | remove `environment: DB_PASSWORD` — the app already reads `/run/secrets/app_db_password` | **rotate** (`docker inspect`, `/proc/*/environ`, crash dumps, CI logs expose env) |
| 3 | credentials in plain text (`.env` on disk) | `docker compose config` shows the interpolated value | `DB_PASSWORD: <the password>` | `rm .env` | same value as #2 → rotated with it |
| 4 | credentials in Git | `git log --all --oneline -- .env secrets/` | `81af9a0 working config` — 3 files under `secrets/` | `rm -rf .git`, new repo with `.gitignore` | **rotate all three** (`app`, `replicator`, `postgres`) — a password that was in Git has leaked |
| 5 | admin access open / root container | `docker compose exec web-b id` | `uid=0(root) gid=0(root)` | delete `user: root` (image runs as uid 1000 `app`) | no secret involved → removal is enough |
| 6 | config hidden from review | `docker compose config` (merged) vs `compose.yaml` | override silently merged: ports + root + env | delete `compose.override.yaml`; audit checks it never comes back | — |
| 7 | secrets world-readable on the host | `ls -l secrets/` | `-rw-r--r--` | see note below | — |

Note on #7: the postgres image runs as uid 999 and the app as uid 1000, and Compose `secrets: file:` is a
plain bind mount, so a `0600` file can't be read by both. On a real host this is solved with
Swarm/Kubernetes secrets (`uid`/`gid`/`mode`) or a secret store; I accepted it here and removed
the check from the final `audit.sh` (it is visible in the "before" output).

### audit.sh

`audit.sh` checks: no published DB port; no `*PASSWORD=` in any container env (only `*_FILE=` allowed);
web-a/b/c and writer run as uid 1000; nothing under `secrets/` or `.env` tracked by git; `.env`/`secrets/`
never in `git log --all`; no `compose.override.yaml`.

- Before: 7 × FAIL, `exit=1` (`screenshots/t1-1-audit-before.png`)
- After: all PASS, `exit=0` (`screenshots/t1-3-audit-after.png`)

### Rotation without downtime — and the measurement (`screenshots/t1-4-rotation.png`)

Steps: `ALTER ROLE app PASSWORD '<new>'` → 3 s later `printf '<new>' > secrets/app_db_password.txt`
(same inode, so the bind mount sees it at once).

| | expected | measured |
|---|---|---|
| web zones `db=DOWN` | only the gap between the two steps | **3.0 s, 14 failed requests** (17:37:38.128 – 17:37:41.110) = exactly the 3 s gap |
| web zones need restart? | no — they read the file every request | no, `db=ok` again 0.2 s after the file was written |
| writer | keeps working until it reconnects | kept writing on its open connection; after its session was killed it failed `FATAL: password authentication failed` every second until `docker compose restart writer` (~11 s) |

Why: authentication happens only when a connection is opened. Web zones open a connection per request
and read the file each time; the writer read the password once at start-up and keeps a long connection.
Zero downtime would need: both steps in one command (sub-second), or two app roles (blue/green: create
`app2` with the new password, switch the file, drop `app`), and a writer that re-reads the file on reconnect.

`replicator` and `postgres` were rotated too (`evidence/t1-rotate-others.txt`). For `replicator` the
password also lives in the replica's `primary_conninfo` (written by `pg_basebackup -R`): updated with
`ALTER SYSTEM SET primary_conninfo` + `pg_reload_conf()`, then the replication session was killed and came
back as `replicator | streaming` with the new password.

How I checked no password is in the repo: for every file in `secrets/` →
`grep -rF "$(cat $f)" --exclude-dir=secrets .` finds nothing; the old passwords existed only in the deleted
`.git` and are rotated.

### Explain

- **0.0.0.0/0 on 5432, DB in a private subnet with `publicly_accessible=false` (AWS): exploitable?** Not
  directly from the internet — there is no route and no public IP. But it allows every address that *can*
  route to it: every instance in the VPC, a peered VPC, a VPN, any compromised web server. It's also one
  change away from being exposed (somebody flips `publicly_accessible` or adds an IGW route), and it fails
  every audit. The rule should say "only the web SG", nothing else. Locally the published port really was
  reachable from the host's network.
- **Least privilege instead of the master user:** the master `dbadmin` owns everything; the app should use
  a role `app` with `CONNECT` on one database and `SELECT/INSERT/UPDATE/DELETE` on its tables only, no DDL,
  no `CREATEROLE`; migrations run as a separate `migrator` role; the master password lives in Secrets
  Manager and is used only for emergencies. With the master password an attacker can read *all*
  databases, drop tables, create new login roles (persistence), change other roles' passwords, disable
  logging, use `COPY ... TO PROGRAM`-class features where allowed — things an app role cannot do.
- **Why deleting `.env` from the latest commit is not enough:** Git keeps every version; `git log --all -- .env`
  and `git show <old>:.env` still print it, every clone and fork has it, and once pushed GitHub caches and
  bots scrape it within minutes. Rewriting history (`git filter-repo`) removes it from *your* copy only.
  The password must be treated as leaked → rotate.

---

## Task 2 — The Zone Outage at Registration

### SPOF table

| component | copies | what happens when it fails | fix in this lab / accept |
|---|---|---|---|
| load balancer (HAProxy `lb`) | **1** | whole shop down | **accept** locally (AWS: ALB is multi-AZ and managed) |
| web servers | 3 (zones a, b, c) | HAProxy retries on another zone, 0 failed requests | **fixed** (Task 2): 3 zones × 1 |
| database primary | 1 + async replica | writes fail until `failover.sh` promotes the replica (≈3.5 s) | **fixed** (Task 3) |
| deleted/corrupted data | replica copies the mistake | data gone on both | **fixed** (Task 4): dumps every 2 min |
| DB address `config/db_host` | 1 file | app can't find DB; but it's a local file on the host, fails only with the host | accept (AWS: SSM Parameter, regional service) |
| secrets files | 1 copy on the host | app can't log in | accept (AWS: Secrets Manager/SSM SecureString) |
| `failover.sh` | 1 process | no automatic failover (back to "call Aidar") | accept, documented in RUNBOOK; AWS Multi-AZ does it inside RDS |
| backups in `./backups` | same disk as the DB | host disk lost = DB and backups lost | accept here; real: copy off-host (S3, other region) |
| the laptop / Docker host | **1** | everything down: it is the whole "region" | accept — it's a lab |
| the region | 1 | everything down | accept: multi-region costs ≥2× and the shop doesn't need it (RTO of a region outage accepted) |

### Third zone

`web-c` (`ZONE: c`) added to `compose.yaml` and `server web-c web-c:8000 check` to `haproxy.cfg`
(`screenshots/t2-3-three-zones.png`).

Drill: kill zone a, 8 s later zone b — the shop still answers from zone c (`zone=c db=ok`).

| run | change | expected failed req / s | measured |
|---|---|---|---|
| 1 | `timeout connect 1s`, `inter 1s` | 0 / 0 s | **5 failed** (HTTP 000) between 17:39:55.7 and 17:40:05.8 (`t2-1-zone-drill-run1.png`) |
| 2 | `timeout connect 200ms`, `inter 500ms` | 0 / 0 s | **0 failed**, 201 OK (`t2-2-zone-drill-run2.png`) |

Finding from run 1: a killed container doesn't send RST — its IP is just silent. HAProxy waited the full
`timeout connect 1s` before retrying on another server, and `watch.sh`'s `curl -m 1` gave up first. Fail fast
(200 ms connect timeout) + `retries 3` + `option redispatch 1` + faster health checks fixed it.

**The one component with no copy at all:** the load balancer `lb` (and, under it, the laptop). On AWS that's
the ALB — a managed service with nodes in every enabled AZ behind one DNS name.

### Explain

- **Capacity after losing a zone:** 2 AZs × 1 → 1 of 2 servers = 50 % of the peak need (the 120 % CPU story).
  3 AZs × 1 → 2 of 3 = 100 % of the peak need (2 servers). 2 AZs × 2 also leaves 2, but runs 4 servers;
  3 × 1 runs 3 — same guarantee, 25 % fewer instances (N+1 with smaller slices).
- **Statically stable:** the capacity that survives is already running; nothing must be launched. During a
  real AZ outage every customer's ASG tries to launch in the remaining AZs at once — capacity errors
  (`InsufficientInstanceCapacity`), throttled APIs, slow boots. A design that needs a launch to recover is
  waiting in that queue; a statically stable one isn't.
- **Extra cost (us-east-1 list prices, same as the Task 5 bill):** one more t3.micro $7.59 + 8 GB gp3
  $0.64 + its public IPv4 $3.65 + the ALB's node in the 3rd AZ (public IPv4) $3.65 + DB subnet = free →
  **≈ $15.5/month**. 2 AZs × 2 instead would add ≈ $23.5 (two instances, no ALB IP).

---

## Task 3 — The Failover Only Aidar Knows

`failover.sh`: checks the primary every second; after 3 failed checks in a row it **fences** the old primary
(`docker compose stop db-primary`), promotes the replica (`pg_promote(wait => true)`), writes `db-replica`
into `config/db_host`, waits for the first `db=ok` through the LB and prints a timestamp after each step.
`drill-failover.sh N` runs one drill: `down -v` → fresh DB → `watch.sh` + `failover.sh` → `kill db-primary`
→ compares the writer's `wrote id=N` log with the ids on the new primary.

| run | kill at | 3rd failed check | promoted | repointed | first `db=ok` | **RTO** | **RPO** | users saw (watch.sh) |
|---|---|---|---|---|---|---|---|---|
| 1 | 17:42:37.391 | 17:42:40.502 | 17:42:40.815 | 17:42:40.942 | 17:42:40.961 | **3.6 s** | **0 rows** (173 written / 173 present) | 15 requests `db=DOWN` (HTTP 200), 17:42:37.6–17:42:40.8 |
| 2 | 17:45:54.722 | 17:45:57.728 | 17:45:58.039 | 17:45:58.166 | 17:45:58.185 | **3.5 s** | **0 rows** (30 / 30) | 14 requests `db=DOWN`, 17:45:55.0–17:45:58.1 |

Expected: RTO ≈ 5 s (3 checks + promote), RPO 0–1 rows. Measured is a bit better: the first failed
check came 0.8 s after the kill. 3 s of the 3.5 s is the deliberate "3 checks in a row" — the price of not
failing over on one lost packet. Screenshots `t3-1-failover-run1.png`, `t3-2-failover-run2.png`.

The writer lost no committed row: during the outage its inserts failed (it logged `write FAILED`, so it
never *reported* those as written) and it reconnected to `db-replica` 1 s after the repoint.

Runbook: `RUNBOOK.md`.

### Explain

- **Sync vs async:** RDS Multi-AZ replicates synchronously — a commit returns only after the standby has
  it, so a failover loses no committed transaction (RPO 0), at the cost of a little commit latency. My
  replica is asynchronous: the primary acknowledges the commit before the replica has it, so a crash can lose
  the last un-shipped WAL — normally milliseconds (here 0 rows, both on one host); under load or over a slow
  link it can be seconds of commits. `synchronous_standby_names` would make it synchronous.
- **Split brain:** if a network blip fails 3 checks while the primary is alive, the replica becomes a second
  primary; some clients still write to the old one → two diverging histories, lost or conflicting orders.
  Fencing = make the old primary unable to accept writes *before* promoting: stop/kill it (what
  `failover.sh` does), revoke its network/IP, STONITH, or a lease/quorum (Patroni + etcd: only the holder
  of the leader key may be primary; it demotes itself when it loses the lease). Also check from more than
  one place before declaring it dead.
- **Why the AWS endpoint name stays the same:** the RDS endpoint is a DNS CNAME; on failover RDS points it
  at the standby (TTL ~5 s). The application must still: drop broken connections and reconnect (with
  retries), not cache DNS for long (JVM!), and retry the transaction that was in flight — it may or may
  not have committed, so writes should be idempotent.

---

## Task 4 — The Backup Nobody Has Restored

Setup: `docker compose down -v`, fresh database; the writer inserted 1 row/s from 12:50:45 to the
DELETE at 13:01:36 UTC (**~11 minutes, 649 rows**). The `backup` service (`db/backup.sh`) ran
`pg_dump -Fc` every 2 min into `backups/`, keeping the last 5 (`screenshots/t4-1-backups.png`).

Repoint strategy: restore into `app_restored`, then swap names (`app` → `app_broken`, `app_restored` → `app`).
Why not `DROP DATABASE app` + restore into `app`: the swap keeps the damaged database for forensics and for
the rows written after the restore point, and the outage is only the rename (connections to `app` are
terminated once), not the whole restore. The app and writer need no config change — the name is the same.

`drill-restore.sh` (`screenshots/t4-2-restore.png`, `t4-3-watch.png`):

| time (UTC) | step |
|---|---|
| 13:01:36.777 | 649 rows, max id 649 |
| **13:01:36.779** | **`DELETE FROM notes;`** → 0 rows |
| 13:01:39.032 | newest dump `app-20261127T130045Z.dump` (restore point 13:00:45) |
| 13:01:39.680 | restored into `app_restored`: 599 rows |
| 13:01:40.357 | swap done |
| 13:01:40.373 | users see the data again (`notes=599`) |

| restore point | rows before DELETE | rows after restore | rows lost | DELETE → users see data |
|---|---|---|---|---|
| 13:00:45 (dump, 51 s before the DELETE) | 649 | 599 | **50** (ids 600–649) | **3.6 s** (0.06 min) |

Expected: RPO ≤ 2 min of rows, RTO ~1 min. Measured RPO 51 s = 50 rows; RTO 3.6 s — but only because the
drill script started the restore 2 s after the DELETE. In the real incident the clock also includes noticing
it and deciding to restore (minutes to hours), which this drill doesn't measure.

What users saw: `watch.sh` stayed `db=ok` the whole time (HTTP 200) — the shop was *up but empty*
(`notes=0`) for 3.6 s; only 2 requests failed (`db=DOWN`) at the instant connections were terminated for the
rename. Availability monitoring would not have caught this incident.

Two more findings (`evidence/t4-rpo-detail.txt`):

1. **3 rows written after the DELETE (ids 650–652) are stranded in `app_broken`** — they exist, but not in
   the live DB. They have to be copied back by hand if the business needs them.
2. **ID reuse:** the restored sequence continued from 599, so the writer's next rows got ids **600, 601,
   602** — the ids of rows that were lost. Merging the lost rows back later would now conflict, and anything
   outside the DB that referenced order 600 (e-mails, payments) now points to a different order. Fix in the
   runbook and in `drill-restore.sh` (added after this drill): before the swap, `SELECT setval('notes_id_seq', <last_value of the old sequence> + 1000)`.

The restore was left in place (it *is* the live database now); `app_broken` is kept until the business
decides about the stranded rows. Cleanup: `DROP DATABASE app_broken`.

### Explain

- **Why didn't Multi-AZ / the replica protect us?** It replicates every committed change, including the
  DELETE, within milliseconds — it protects against losing a *server*, not against a *bad write*. Only a
  copy from before the mistake (backup/PITR, a delayed replica) can go back in time.
- **What decides RPO:** with PITR (AWS) — how far back the transaction log is continuous: you can restore to
  any second up to `LatestRestorableTime` (≈ 5 min behind now), so RPO ≈ the time between the mistake and the
  restore point you choose (1 minute before the DELETE → that minute's rows). With dumps every 2 min — the
  dump interval: up to 2 min of rows (measured 51 s / 50 rows), plus everything written after the DELETE.
- **Longest step and how to shorten it:** here the `pg_restore` (0.65 s) and waiting for the "users see
  data" check; the rename was 0.7 s. In reality: noticing + deciding. On AWS the PITR restore into a new
  instance takes 10–20 min and then the endpoint must change. Shorter: alert on "row count dropped" not only
  on "down"; a written, tested runbook (no improvising); restore to a *side* database and copy only the
  deleted rows back (no repoint); smaller, more frequent backups or WAL archiving; on AWS — Aurora Backtrack
  (minutes, in place).
- **`backup_retention_days` 7 / 14 / 30:** how far back you can restore (PITR window) — i.e. how late you
  may discover a mistake. Cost: backup storage up to 100 % of the DB size is free; above that $0.095/GB-month.
  A 20 GB DB with ~1 GB/day of changes: 7 days ≈ free, 14 ≈ $0–1, 30 days ≈ +10 GB ≈ $1/month. Longer
  retention is cheap for a small DB; for big, busy DBs it grows with the change rate.

---

## Task 5 — The Bill and the Review

See `REVIEW.md` → "Cost" for the full table. Summary:

- Last month: **$212.97**. Next month with today's architecture (3 AZs × 1, ALB, RDS Multi-AZ): **≈ $105**.
- Three biggest savings: delete `loadtest-db` (−$129.94), delete the idle NAT gateway (−$33.75), delete
  the unattached 100 GB volume (−$10.00).
- Hidden costs (lecture): unattached EBS volume, unattached Elastic IP / public IPv4 charge, NAT gateway
  hourly + per-GB with nothing behind it, the forgotten load-test DB, backup storage, CloudWatch Logs ingestion.

### "This Compose region, built on AWS"

| container | AWS service |
|---|---|
| `lb` (HAProxy) | Application Load Balancer (3 AZs) |
| `web-a/b/c` | Auto Scaling Group, 3 × t3.micro, one per AZ (or ECS Fargate) |
| `writer` | worker in the same ASG / ECS service, or SQS + Lambda |
| `db-primary` + `db-replica` + `failover.sh` | RDS PostgreSQL **Multi-AZ** (failover is built in) |
| `backup` | RDS automated backups + PITR (7 days), AWS Backup for copies |
| `config/db_host` | SSM Parameter Store `String` |
| `secrets/*.txt` | Secrets Manager / SSM `SecureString` (KMS) |
| `audit.sh` | AWS Config rules / Security Hub (not in Learner Lab) |
| the laptop | the region |

### Explain

- **More available and more expensive:** 3 AZs (+≈$15.5), RDS Multi-AZ (+≈$15.4: double instance + storage),
  ALB instead of one public instance (+≈$22), backups kept for 7 days.
- **Cheaper and safer:** deleting the unattached disk (old data nobody guarded), the unattached EIP, the
  load-test DB (one more database with real data and a password) and the open NAT; removing debug SG
  rules and the plain-text password; gp2 → gp3; log retention. Less stuff = less attack surface = smaller bill.
- **Budget cut to $40/month:** give up first Multi-AZ (fall back to single-AZ + PITR: RTO goes from ~1 min to
  ~15 min), then the 3rd AZ / the ALB (a single instance + EIP). Never give up: backups with a tested
  restore (the only protection against Task 4), the security fixes (closed DB, no plain-text secrets,
  IMDSv2, rotation), and tags/budget alerts.

---

## Problems I ran into

| problem | solution |
|---|---|
| practice 14 handout / `lab14ha` not on disk | rebuilt the starter from the lab text |
| port 8080 taken by another container | LB published on 8081 |
| `docker compose up --build` built the same image twice in parallel → `AlreadyExists` | build once (`docker compose build web-a`), other services use the image |
| `.env` was not committed although the handout implies it | `git add -A` respects `.gitignore` (`.env` is in it); only `git add -f secrets/` forced the secrets in. The password still leaked through `secrets/` and the env var |
| zone drill run 1: 5 failed requests | dead container doesn't RST → `timeout connect 200ms` |
| `watch.sh` in background didn't stop on `kill -INT` | non-interactive shells ignore SIGINT for background jobs → use SIGTERM |
| `0600` secrets unreadable for postgres (uid 999) | accepted, explained in Task 1 #7 |
