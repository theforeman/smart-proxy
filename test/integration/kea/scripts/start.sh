
#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
IMAGE=${KEA_TEST_IMAGE:-localhost/smart-proxy-kea-test:dev}
CONTAINER=${KEA_TEST_CONTAINER:-smart-proxy-kea-test}
PORT=${KEA_TEST_PORT:-18123}

if podman container exists "$CONTAINER"; then
  echo "Container '$CONTAINER' already exists. Run scripts/stop.sh first." >&2
  exit 1
fi

cleanup_on_error() {
  echo 'Kea test container failed startup or verification.' >&2

  if podman container exists "$CONTAINER"; then
    podman logs "$CONTAINER" >&2 || true
    podman rm -f "$CONTAINER" >/dev/null 2>&1 || true
  fi
}

podman build -t "$IMAGE" -f "$ROOT/Containerfile" "$ROOT"

# Register cleanup before starting the container.
trap cleanup_on_error ERR

podman run --detach --name "$CONTAINER" \
  --publish "127.0.0.1:${PORT}:18123/tcp" \
  "$IMAGE" >/dev/null

KEA_TEST_PORT="$PORT" "$ROOT/scripts/verify.sh"

trap - ERR

printf 'Kea test service available at http://127.0.0.1:%s/\n' "$PORT"
