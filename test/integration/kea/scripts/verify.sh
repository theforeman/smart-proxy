#!/usr/bin/env bash
# Readiness check + real Kea API smoke test, without Smart Proxy.
set -Eeuo pipefail

URL=${KEA_TEST_URL:-http://127.0.0.1:${KEA_TEST_PORT:-18123}/}
USER=${KEA_TEST_USER:-kea}
PASSWORD=${KEA_TEST_PASSWORD:-kea}

command -v curl >/dev/null || { echo 'curl is required' >&2; exit 1; }
command -v jq >/dev/null || { echo 'jq is required' >&2; exit 1; }

kea_request() {
  local command=$1
  local arguments=${2:-'{}'}
  local body
  body=$(jq -nc --arg command "$command" --argjson args "$arguments" \
    '{command:$command,service:["dhcp4"],arguments:$args}')
  curl --fail --silent --show-error --connect-timeout 2 --max-time 5 \
    --user "$USER:$PASSWORD" \
    --header 'Content-Type: application/json' \
    --data "$body" "$URL"
}

ready=false
for _ in {1..60}; do
  if reply=$(kea_request config-get 2>/dev/null) && \
    jq -e '.[0].result==0 and
      (.[0].arguments.Dhcp4.subnet4 | any(.id==1 and .subnet=="192.168.122.0/24"))' \
      >/dev/null <<<"$reply"; then
    ready=true
    break
  fi
  sleep 1
done

if [[ "$ready" != true ]]; then
  echo "Kea did not become ready at $URL" >&2
  exit 1
fi

reply=$(kea_request lease4-get-all '{"subnets":[1]}')
if ! jq -e '.[0].result==0 or .[0].result==3' >/dev/null <<<"$reply"; then
  echo "Kea lease_cmds hook check failed: $reply" >&2
  exit 1
fi

# Use an address outside the DHCP pool and a unique MAC for each run.
slot=$((210 + RANDOM % 30))
ip="192.168.122.${slot}"
mac="02:00:$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n' | sed 's/../&:/g;s/:$//')"
hostname="smart-proxy-smoke-${slot}.example.test"
created=false

cleanup() {
  if [[ "$created" == true ]]; then
    local args
    args=$(jq -nc --arg mac "$mac" \
      '{"subnet-id":1,"identifier-type":"hw-address","identifier":$mac}')
    kea_request reservation-del "$args" >/dev/null || true
  fi
}
trap cleanup EXIT

lookup=$(jq -nc --arg ip "$ip" '{"subnet-id":1,"ip-address":$ip}')
reply=$(kea_request reservation-get "$lookup")
if ! jq -e '.[0].result==3' >/dev/null <<<"$reply"; then
  echo "Test IP $ip is already reserved: $reply" >&2
  exit 1
fi

add=$(jq -nc --arg mac "$mac" --arg ip "$ip" --arg hostname "$hostname" \
  '{reservation:{"subnet-id":1,"hw-address":$mac,"ip-address":$ip,"hostname":$hostname}}')
reply=$(kea_request reservation-add "$add")
if ! jq -e '.[0].result==0' >/dev/null <<<"$reply"; then
  echo "Reservation creation failed: $reply" >&2
  exit 1
fi
created=true

reply=$(kea_request reservation-get "$lookup")
if ! jq -e --arg mac "$mac" --arg ip "$ip" \
  '.[0].result==0 and .[0].arguments["hw-address"]==$mac and .[0].arguments["ip-address"]==$ip' \
  >/dev/null <<<"$reply"; then
  echo "Reservation lookup failed: $reply" >&2
  exit 1
fi

delete=$(jq -nc --arg mac "$mac" \
  '{"subnet-id":1,"identifier-type":"hw-address","identifier":$mac}')
reply=$(kea_request reservation-del "$delete")
if ! jq -e '.[0].result==0' >/dev/null <<<"$reply"; then
  echo "Reservation deletion failed: $reply" >&2
  exit 1
fi
created=false

reply=$(kea_request reservation-get "$lookup")
if ! jq -e '.[0].result==3' >/dev/null <<<"$reply"; then
  echo "Deleted reservation was still found: $reply" >&2
  exit 1
fi

trap - EXIT
echo 'PASS: Kea is ready; subnet, lease hook, reservation create/read/delete work.'
