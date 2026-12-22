#!/usr/bin/env bash
set -Eeuo pipefail

CONTAINER=${REDFISH_SUSHY_TEST_CONTAINER:-smart-proxy-redfish-sushy-test}
CONFIG_DIR=${REDFISH_SUSHY_TEST_CONFIG_DIR:-/tmp/smart-proxy-redfish-sushy-test}

if podman container exists "$CONTAINER"; then
  podman rm --force --time 0 "$CONTAINER"
else
  printf 'Container %s is not running or does not exist.\n' "$CONTAINER"
fi

if [[ -e "$CONFIG_DIR" || -L "$CONFIG_DIR" ]]; then
  if [[ -f "$CONFIG_DIR/.smart-proxy-redfish-test-config" ]]; then
    rm -rf "$CONFIG_DIR"
  else
    echo "Refusing to remove config directory '$CONFIG_DIR': ownership marker is missing." >&2
    exit 1
  fi
fi
