#!/bin/bash
# Task 4 backup service: pg_dump -Fc of the current primary every 2 minutes, keep the last 5 dumps.
export PGPASSWORD=$(cat /run/secrets/postgres_password)
while true; do
  f=/backups/app-$(date -u +%Y%m%dT%H%M%SZ).dump
  if pg_dump -h "$(cat /config/db_host)" -U postgres -Fc app > "$f.tmp"; then
    mv "$f.tmp" "$f"
    echo "$(date -u +%T) backup ok $f $(stat -c %s "$f") bytes"
  else
    rm -f -- "$f.tmp"
    echo "$(date -u +%T) backup FAILED"
  fi
  ls -1t /backups/app-*.dump 2>/dev/null | tail -n +6 | xargs -r rm -f --
  sleep 120
done
