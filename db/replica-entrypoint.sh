#!/bin/bash
# Streaming replica: clone the primary once, then run as a hot standby.
set -e
if [ ! -s "$PGDATA/PG_VERSION" ]; then
  echo "cloning db-primary..."
  mkdir -p "$PGDATA" && chown postgres:postgres "$PGDATA" && chmod 700 "$PGDATA"
  export PGPASSWORD=$(cat /run/secrets/replicator_password)
  gosu postgres pg_basebackup -h db-primary -U replicator -D "$PGDATA" -R -X stream -P
fi
exec gosu postgres postgres
