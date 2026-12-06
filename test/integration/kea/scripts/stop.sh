#!/usr/bin/env bash
set -Eeuo pipefail

CONTAINER=${KEA_TEST_CONTAINER:-smart-proxy-kea-test}
if podman container exists "$CONTAINER"; then
  podman rm --force "$CONTAINER"
else
  printf 'Container %s is not running or does not exist.\n' "$CONTAINER"
fi
