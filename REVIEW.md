# REVIEW — Narxoz Shop: available, secure, affordable

For: Head of IT. Variant: Local Compose "region" (costs: the same design built on AWS, us-east-1 list prices).

## 1. Architecture as it is now

```
                         users
                           │  :8081
                    ┌──────▼──────┐
                    │  lb HAProxy │  health check /health every 500 ms, retries 3, redispatch,
                    └──┬────┬───┬─┘  connect timeout 200 ms
          ┌────────────┘    │   └────────────┐
   ┌──────▼─────┐   ┌──────▼─────┐   ┌──────▼─────┐
   │ web-a  (a) │   │ web-b  (b) │   │ web-c  (c) │   uid 1000, no secrets in env,
   └──────┬─────┘   └──────┬─────┘   └──────┬─────┘   read db_host + password file per request
          └────────────────┼────────────────┘
                           │  host = config/db_host           writer (1 row/s)
                    ┌──────▼──────┐   streaming (async)   ┌─────────────┐
                    │ db-primary  │ ────────────────────► │ db-replica  │
                    └──────┬──────┘                       └──────▲──────┘
                           │ pg_dump -Fc every 2 min              │ pg_isready 1/s
                    ┌──────▼──────┐                       ┌──────┴──────┐
                    │ backup → ./backups (last 5)          │ failover.sh │ 3 fails → fence,
                    └─────────────┘                       └─────────────┘ promote, repoint
   secrets/*.txt (bind-mounted files, gitignored)   no DB port published   audit.sh = PASS
```

AWS equivalent: ALB → ASG 3 × t3.micro in 3 AZs → RDS PostgreSQL Multi-AZ (PITR 7 days),
DB host in SSM Parameter Store, password in SecureString, IMDSv2 required.

## 2. Game days — expected vs measured

| drill | expected | measured | evidence |
|---|---|---|---|
| T1 rotate `app` password (3 s between the 2 steps) | only the gap | web: **3.0 s / 14 req `db=DOWN`**; writer: failing from its next reconnect until restart (~11 s) | `t1-4-rotation.png` |
| T2 kill zone a, then b — run 1 (`connect 1s`) | 0 failed | **5 failed** (HTTP 000) | `t2-1-zone-drill-run1.png` |
| T2 kill zone a, then b — run 2 (`connect 200ms`) | 0 failed | **0 failed / 201** | `t2-2-zone-drill-run2.png` |
| T3 kill primary — run 1 | RTO ~5 s, RPO 0–1 | **RTO 3.6 s, RPO 0**, 15 req `db=DOWN` | `t3-1-failover-run1.png` |
| T3 kill primary — run 2 | RTO ~5 s, RPO 0–1 | **RTO 3.5 s, RPO 0**, 14 req `db=DOWN` | `t3-2-failover-run2.png` |
| T4 `DELETE FROM notes` → restore newest dump | RPO ≤ 2 min, RTO ~1 min | **RPO 50 rows (51 s)**, data back **3.6 s** after the DELETE (detection not included); shop stayed "up but empty"; 3 rows stranded in `app_broken`; ids 600–602 reused | `t4-2-restore.png` |

## 3. Security audit (Task 1)

Before (the "temporary debug access"):

```
FAIL   db-primary publishes no port (got: {"5432/tcp":[{"HostIp":"","HostPort":"5432"}]})
FAIL   no PASSWORD= in any container's environment (got: 1)
PASS   web-a does not run as root
FAIL   web-b does not run as root (got: 0)
PASS   writer does not run as root
FAIL   nothing under secrets/ or .env is tracked by git (got: 3)
FAIL   .env and secrets/ never appear in git log --all (got: 1)
FAIL   no password file is world-readable (got: 3)
FAIL   no compose.override.yaml silently merged (got: present)
exit=1
```

After (override and `.env` deleted, old Git history destroyed, all three passwords rotated):

```
PASS   db-primary publishes no port
PASS   no PASSWORD= in any container's environment
PASS   web-a does not run as root
PASS   web-b does not run as root
PASS   writer does not run as root
PASS   nothing under secrets/ or .env is tracked by git
PASS   .env and secrets/ never appear in git log --all
PASS   no compose.override.yaml silently merged
exit=0
```

(`audit.sh` also checks `web-c` once it exists. The world-readable check was dropped — accepted risk, see §6.)

## 4. Cost

### Last month's bill → next month

| # | line | last month | decision | next month | reason |
|---|---|---|---|---|---|
| 1 | EC2 t3.micro `shop-web` 730 h | $7.59 | **replace**: ASG 3 × t3.micro, 1 per AZ | $22.77 | Task 2 rule: lose any AZ, keep 2 servers |
| 2 | EBS gp2 8 GB | $0.80 | **resize/replace**: gp3 8 GB × 3 | $1.92 | gp3 is 20 % cheaper, same or better IOPS |
| 3 | EBS gp2 100 GB `old-db-disk`, unattached | $10.00 | **delete** (snapshot first if anyone needs it) | $0.00 | pays for nothing; also old data nobody guards |
| 4 | Public IPv4: shop-web + unattached EIP | $7.30 | **release** the EIP; 3 instances + 3 ALB nodes | $21.90 | $0.005/h per public IPv4, attached or not |
| 5 | NAT gateway `nat-test`, empty subnet | $33.75 | **delete** | $0.00 | $0.045/h + $0.045/GB for nothing |
| 6 | RDS db.m5.large `loadtest-db` | $129.94 | **delete** (final snapshot) | $0.00 | load test ended; 61 % of the bill |
| 7 | RDS db.t3.micro `shop-db` + 20 GB | $15.44 | **resize**: Multi-AZ (Task 3) | $30.88 | 2 × $13.14 + 20 GB × $0.23 |
| 8 | RDS backup storage beyond free | $2.85 | **keep**, 7-day retention | $0.00 | free up to the DB size once loadtest-db's backups are gone |
| 9 | CloudWatch Logs 10 GB in / 10 GB stored | $5.30 | **keep**, retention 14 days | $5.15 | ingestion is the cost; stored drops |
| new | ALB (730 h + ~1 LCU) | — | **add** | $22.27 | the multi-AZ entry point |
| | **Total** | **$212.97** | | **≈ $104.89** | −51 % with more availability |

Hidden costs (from the lecture): #3 unattached EBS, #4 idle Elastic IP / public IPv4, #5 idle NAT
gateway (hourly + per GB), #6 forgotten test resource, #8 backup storage, #9 log ingestion.

Three biggest savings: **loadtest-db −$129.94**, **NAT gateway −$33.75**, **old-db-disk −$10.00**.

Night/weekend schedule (practice Stretch): only for a dev copy. A dev ASG of 3 running 08:00–20:00
Mon–Fri = 60 h/week instead of 168 h → saves 3 × 108 h × 4.33 ≈ 1 403 instance-hours ≈ $14.6/month.
Not used for the shop itself (students register at night).

## 5. Decisions (ADRs)

### ADR-1: 3 AZs × 1 instance instead of 2 AZs × 2
- **Decision:** one web server per AZ in three AZs, desired = 3.
- **Alternatives:** 2 × 1 (cheapest, loses 50 % in an outage); 2 × 2 (4 servers); 2 × 1 + scale-out on failure.
- **Trade-off:** statically stable with 3 servers instead of 4; one more subnet and ALB node to run.
  Scale-out-on-failure depends on launching during the outage, when everyone else is launching too.
- **Cost:** +≈$15.5/month vs 2 × 1; −≈$8/month vs 2 × 2.

### ADR-2: RDS Multi-AZ (sync) instead of a self-managed async replica + failover script
- **Decision:** Multi-AZ on AWS; locally the async replica + `failover.sh` with fencing.
- **Alternatives:** single-AZ + PITR only; read replica promoted by a script (what Local does); Aurora.
- **Trade-off:** sync replication → RPO 0 and failover done by AWS (~1–2 min, same endpoint), no "call
  Aidar". The script measured RTO 3.5 s but RPO > 0 is possible and it is one more process to keep alive.
  The standby is not readable.
- **Cost:** +$15.44/month (doubles the DB line).

### ADR-3: PITR (AWS) / dumps every 2 minutes (Local) as the only protection against bad writes
- **Decision:** automated backups, 7 days; locally `pg_dump -Fc` every 2 min, keep 5, restore tested.
- **Alternatives:** daily snapshots only (RPO 24 h); WAL archiving + PITR locally (pgBackRest/WAL-G);
  delayed replica.
- **Trade-off:** HA copies mistakes in milliseconds (Task 4), only backups go back in time. Dumps are simple
  but RPO = interval and every dump is a full copy; PITR has RPO ≈ 5 min but restores into a *new*
  instance (slow, endpoint changes).
- **Cost:** backups up to the DB size are free; 14/30 days = more snapshot storage at $0.095/GB-month.

### ADR-4: no NAT gateway — public subnets for the web tier, DB in subnets with no internet route
- **Decision:** web instances in public subnets (SG: only ALB on 80, no 22), DB in isolated subnets.
- **Alternatives:** private subnets + NAT (1 per AZ for HA = 3 × $32.85); VPC endpoints for SSM/S3.
- **Trade-off:** public IPv4 on instances ($3.65 each) but no $99/month for 3 NATs; inbound is still
  closed by SGs, admin access via SSM Session Manager, not SSH.
- **Cost:** saves ≈$88/month vs NAT per AZ.

## 6. Risks we accept

| risk | why we accept it |
|---|---|
| single load balancer locally | on AWS it is the ALB (managed, multi-AZ) |
| one region | multi-region costs ≥ 2× and a region outage is rare; RTO for it is "restore from a backup in another region" |
| backups on the same host/disk locally | lab only; on AWS backups are in S3 (11 9s), copy to another region if the budget allows |
| async replica can lose the last commits | measured 0 rows; Multi-AZ on AWS removes it |
| `failover.sh` is one process | documented in RUNBOOK; Multi-AZ on AWS replaces it |
| secret files readable by other host users | single-user host; real platforms set uid/gid/mode on secrets |
| `config/db_host` / SSM parameter is one value | regional service; a wrong value is visible in `curl` output (`dbhost=`) |
