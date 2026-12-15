#!/usr/bin/env bash
set -Eeuo pipefail

IMAGE=${REDFISH_SUSHY_TEST_IMAGE:-quay.io/metal3-io/sushy-tools:latest}
CONTAINER=${REDFISH_SUSHY_TEST_CONTAINER:-smart-proxy-redfish-sushy-test}
PORT=${REDFISH_SUSHY_TEST_PORT:-18444}
CONFIG_DIR=${REDFISH_SUSHY_TEST_CONFIG_DIR:-/tmp/smart-proxy-redfish-sushy-test}
USERNAME=${REDFISH_SUSHY_TEST_USERNAME:-redfish}
PASSWORD=${REDFISH_SUSHY_TEST_PASSWORD:-redfish}
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

if podman container exists "$CONTAINER"; then
  echo "Container '$CONTAINER' already exists; refusing to start the Redfish test emulator." >&2
  exit 1
fi

if ! command -v ss >/dev/null 2>&1; then
  echo "Cannot check whether TCP port $PORT is available: 'ss' is required." >&2
  exit 1
fi

LISTENERS=$(ss -H -ltn "sport = :$PORT")
if [[ -n "$LISTENERS" ]]; then
  echo "TCP port $PORT is already in use; refusing to start the Redfish test emulator." >&2
  exit 1
fi

if [[ -e "$CONFIG_DIR" || -L "$CONFIG_DIR" ]]; then
  echo "Config directory '$CONFIG_DIR' already exists; refusing to use or remove it." >&2
  exit 1
fi

CONFIG_DIR_CREATED=0
CONTAINER_STARTED=0

cleanup_on_error() {
  echo 'Sushy Redfish emulator failed to start.' >&2
  if [[ -s "$CONFIG_DIR/openssl.log" ]]; then
    cat "$CONFIG_DIR/openssl.log" >&2
  fi
  if (( CONTAINER_STARTED )) && podman container exists "$CONTAINER"; then
    podman logs "$CONTAINER" >&2 || true
    podman rm --force --time 0 "$CONTAINER" >/dev/null 2>&1 || true
  fi
  if (( CONFIG_DIR_CREATED )); then
    rm -rf "$CONFIG_DIR"
  fi
}

trap cleanup_on_error ERR

mkdir -m 0700 "$CONFIG_DIR"
CONFIG_DIR_CREATED=1
touch "$CONFIG_DIR/.smart-proxy-redfish-test-config"
cp "$ROOT/sushy.conf" "$CONFIG_DIR/conf.py"
umask 077
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$CONFIG_DIR/key.pem" -out "$CONFIG_DIR/cert.pem" \
  -days 1 -subj '/CN=localhost' 2>"$CONFIG_DIR/openssl.log"
rm "$CONFIG_DIR/openssl.log"

podman pull "$IMAGE"
podman run --rm --env "REDFISH_SUSHY_TEST_PASSWORD=$PASSWORD" \
  --entrypoint python3 "$IMAGE" \
  -c 'import bcrypt, os; print(bcrypt.hashpw(os.environ["REDFISH_SUSHY_TEST_PASSWORD"].encode(), bcrypt.gensalt()).decode())' \
  > "$CONFIG_DIR/password-hash"
IFS= read -r PASSWORD_HASH < "$CONFIG_DIR/password-hash"
printf '%s:%s\n' "$USERNAME" "$PASSWORD_HASH" > "$CONFIG_DIR/htpasswd"
rm "$CONFIG_DIR/password-hash"

podman run --detach --name "$CONTAINER" \
  --publish "127.0.0.1:${PORT}:8000/tcp" \
  --volume "$CONFIG_DIR:/etc/sushy:ro,Z" \
  --env SUSHY_TOOLS_CONFIG=/etc/sushy/conf.py \
  "$IMAGE" >/dev/null
CONTAINER_STARTED=1

for attempt in $(seq 1 30); do
  if curl --silent --insecure --fail --user "$USERNAME:$PASSWORD" \
    "https://127.0.0.1:${PORT}/redfish/v1/" >/dev/null; then
    trap - ERR
    printf 'Started Sushy Redfish emulator %s at https://127.0.0.1:%s/\n' \
      "$CONTAINER" "$PORT"
    exit 0
  fi
  sleep 1
done

echo 'Sushy Redfish emulator did not become ready.' >&2
cleanup_on_error
exit 1
