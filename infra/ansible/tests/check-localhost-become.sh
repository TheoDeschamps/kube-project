#!/usr/bin/env bash
# Every task delegated to localhost must set `become: false`: the control
# machine (mother) has no passwordless sudo, so an inherited `become: true`
# would hang/fail there.
set -euo pipefail
cd "$(dirname "$0")/.."
offenders=$(yq ea -N '.. | select(tag == "!!map" and has("delegate_to")) | select(.delegate_to == "localhost" and .become != false) | .name' roles/*/tasks/*.yml)
if [ -n "$offenders" ]; then
  echo "FAIL: localhost-delegated tasks without 'become: false':"
  echo "$offenders"
  exit 1
fi
echo "OK: all localhost-delegated tasks set become: false"
