#!/usr/bin/env bash
# Start a disposable PostgreSQL + Kea DHCPv4 + Kea Control Agent environment.
set -Eeuo pipefail

PGDATA=${PGDATA:-/var/lib/pgsql/data}
export PGDATA
pg_started=false
dhcp_pid=''
agent_pid=''

shutdown() {
  local status=$?
  trap - EXIT INT TERM

  if [[ -n "$agent_pid" ]]; then
    kill "$agent_pid" 2>/dev/null || true
    wait "$agent_pid" 2>/dev/null || true
  fi
  if [[ -n "$dhcp_pid" ]]; then
    kill "$dhcp_pid" 2>/dev/null || true
    wait "$dhcp_pid" 2>/dev/null || true
  fi
  if [[ "$pg_started" == true ]]; then
    runuser -u postgres -- pg_ctl -D "$PGDATA" -m fast -w stop >/dev/null 2>&1 || true
  fi
  exit "$status"
}
trap shutdown EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

install -d -m 0700 -o postgres -g postgres "$PGDATA"
install -d -m 0775 -o postgres -g postgres /run/postgresql

if [[ ! -f "$PGDATA/PG_VERSION" ]]; then
  runuser -u postgres -- initdb --pgdata="$PGDATA" \
    --auth-local=peer --auth-host=scram-sha-256 >/dev/null
fi

runuser -u postgres -- pg_ctl -D "$PGDATA" -l /dev/stderr -w start \
  -o '-c listen_addresses=127.0.0.1 -c logging_collector=off'
pg_started=true

# These credentials are disposable test fixtures, never production secrets.
if ! runuser -u postgres -- psql -d postgres -tAc \
  "SELECT 1 FROM pg_roles WHERE rolname = 'kea'" | grep -qx 1; then
  runuser -u postgres -- psql -v ON_ERROR_STOP=1 -d postgres \
    -c "CREATE ROLE kea LOGIN PASSWORD 'kea'"
fi
if ! runuser -u postgres -- psql -d postgres -tAc \
  "SELECT 1 FROM pg_database WHERE datname = 'kea'" | grep -qx 1; then
  runuser -u postgres -- createdb -O kea kea
fi

if ! kea-admin db-version pgsql -h 127.0.0.1 -P 5432 \
  -u kea -p kea -n kea >/dev/null 2>&1; then
  kea-admin db-init pgsql -h 127.0.0.1 -P 5432 \
    -u kea -p kea -n kea
fi

install -d -m 0750 -o kea -g kea /run/kea /var/lib/kea

# Listen on an unprivileged DHCP port; no real DHCP traffic leaves this image.
kea-dhcp4 -c /etc/kea/kea-dhcp4.conf -p 1067 &
dhcp_pid=$!
kea-ctrl-agent -c /etc/kea/kea-ctrl-agent.conf &
agent_pid=$!

# Exit if either component fails. The EXIT trap reaps both and stops PostgreSQL.
wait -n "$dhcp_pid" "$agent_pid"
