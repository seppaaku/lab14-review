#!/bin/bash
set -e
APP_PW=$(cat /run/secrets/app_db_password)
REPL_PW=$(cat /run/secrets/replicator_password)
psql -v ON_ERROR_STOP=1 -U postgres -d app <<SQL
CREATE ROLE app LOGIN PASSWORD '$APP_PW';
CREATE ROLE replicator REPLICATION LOGIN PASSWORD '$REPL_PW';
GRANT ALL ON SCHEMA public TO app;
SQL
echo "host replication replicator all scram-sha-256" >> "$PGDATA/pg_hba.conf"
