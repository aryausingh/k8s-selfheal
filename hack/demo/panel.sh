#!/usr/bin/env bash
# One demo panel: poll the controller log over SSH, print only new lines.
#
# Usage:  ./hack/demo/panel.sh w2      (the recovery)
#         ./hack/demo/panel.sh w3      (the rollback)
#
# Polls rather than following. `kubectl logs -f` through the SSH tunnel returns
# instantly and silently — the tunnel serves ordinary requests but will not
# hold the long-lived watch connection -f needs. Polling also means the panel
# can be started before the controller exists and simply waits.
set -uo pipefail

cd "$(dirname "$0")/../.."
VM=azureuser@20.219.66.205

case "${1:-}" in
  w2) MATCH=fixable;       TITLE="W2: bad revision, good previous  ->  expect RECOVERED" ;;
  w3) MATCH=unrecoverable; TITLE="W3: both revisions bad           ->  expect ROLLED_BACK" ;;
  *)  echo "usage: $0 w2|w3" >&2; exit 2 ;;
esac

OUT=$(mktemp)
trap 'rm -f "$OUT"' EXIT

echo "=== $TITLE ==="
seen=0
while true; do
  if [ "${DEMO_CLUSTER:-vm}" = kind ]; then
    kubectl --context kind-selfheal logs -n k8s-selfheal-system \
      deploy/k8s-selfheal-controller-manager -c manager --tail=400 2>/dev/null
  else
    ssh "$VM" "sudo k3s kubectl logs -n k8s-selfheal-system \
      deploy/k8s-selfheal-controller-manager -c manager --tail=400" 2>/dev/null
  fi | grep "$MATCH" | python3 hack/demo/fmt.py > "$OUT"
  total=$(wc -l < "$OUT" | tr -d ' ')
  # A restarted controller means a shorter log: reset so it reprints instead of
  # going permanently silent.
  [ "$total" -lt "$seen" ] && seen=0
  if [ "$total" -gt "$seen" ]; then
    tail -n +$((seen + 1)) "$OUT"
    seen=$total
  fi
  sleep 3
done
