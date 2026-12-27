#!/usr/bin/env bash
# Stage the demo: controller off, W2 and W3 both left in CrashLoopBackOff.
#
# Safe to re-run — it deletes and rebuilds both workloads, so it doubles as the
# reset between runs. Takes ~4 minutes, almost all of it waiting on the
# kubelet's restart back-off (10s, 20s, 40s), which cannot be skipped.
#
# Usage:  ./hack/demo/stage.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
# DEMO_CLUSTER=kind targets the local kind-selfheal cluster instead of the VM.
if [ "${DEMO_CLUSTER:-vm}" = kind ]; then
  unset KUBECONFIG
  kubectl config use-context kind-selfheal >/dev/null
else
  export KUBECONFIG="$PWD/k3s-arya.yaml"
fi

NS=k8s-selfheal-system
MGR=deploy/k8s-selfheal-controller-manager

say() { printf '\n==> %s\n' "$1"; }

say "checking the cluster"
if ! kubectl get nodes 2>/dev/null; then
  echo
  echo "Cannot reach the cluster. The SSH tunnel is not up." >&2
  echo "Start it in its own terminal and leave it running:" >&2
  echo >&2
  echo "  while true; do ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 \\" >&2
  echo "    -o ServerAliveCountMax=3 -o ConnectTimeout=10 \\" >&2
  echo "    -L 6443:127.0.0.1:6443 azureuser@20.219.66.205; \\" >&2
  echo "    echo \"tunnel dropped \$(date -u +%H:%M:%SZ), reconnecting\"; sleep 2; done" >&2
  echo >&2
  echo "If that says 'address already in use', a tunnel is already running —" >&2
  echo "the problem is elsewhere. Check the VM:  ssh azureuser@20.219.66.205 uptime" >&2
  exit 1
fi

say "controller off (this also wipes in-memory incident state, so each run starts clean)"
kubectl scale -n "$NS" "$MGR" --replicas=0
kubectl wait --for=delete pod -n "$NS" -l control-plane=controller-manager --timeout=90s 2>/dev/null || true

say "clearing any previous run"
kubectl delete deploy rollout-fixable-demo rollout-unrecoverable-demo w1-transient \
  --ignore-not-found --wait=true

say "W2: applying the known-good revision 1"
sed 's/"sleep 1; exit 1"/"sleep 3600"/' hack/manifests/rollout-fixable.yaml | kubectl apply -f -
kubectl rollout status deployment/rollout-fixable-demo --timeout=150s

say "W2: breaking it as revision 2"
kubectl patch deployment rollout-fixable-demo --type=json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/command","value":["sh","-c","sleep 1; exit 1"]}]'

say "W3: applying revision 1, already broken"
sed 's/"echo bad-2; exit 1"/"echo bad-1; exit 1"/' hack/manifests/rollout-unrecoverable.yaml | kubectl apply -f -

say "W3: waiting for revision 1 to crash-loop (needed before revision 2 exists)"
kubectl wait --for=jsonpath='{.status.containerStatuses[0].state.waiting.reason}'=CrashLoopBackOff \
  pod -l app=rollout-unrecoverable-demo --timeout=180s

say "W3: applying the equally broken revision 2"
kubectl patch deployment rollout-unrecoverable-demo --type=json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/command","value":["sh","-c","echo bad-2; exit 1"]}]'

say "waiting for both crash loops to establish"
# Poll by label, not kubectl wait: the rev-2 patch replaces the pod mid-wait and
# a wait bound to the old pod's name dies with NotFound.
#
# Count restarts rather than testing for the CrashLoopBackOff waiting reason. A
# crash-looping pod oscillates between Error (container just exited) and
# CrashLoopBackOff (kubelet waiting out the back-off), so requiring both pods to
# be in the waiting phase in the same instant is a coin flip that reports a
# correctly staged workload as not ready. Three restarts means the back-off is
# established, which is what the demo needs.
restarts() {
  kubectl get pods -l "app=$1" \
    -o jsonpath='{.items[-1:].status.containerStatuses[0].restartCount}' 2>/dev/null || true
}

ok=no
for i in $(seq 1 24); do
  a=$(restarts rollout-fixable-demo)
  b=$(restarts rollout-unrecoverable-demo)
  printf '    %3ds  W2 restarts=%-4s W3 restarts=%s\n' "$((i*10))" "${a:-0}" "${b:-0}"
  if [ "${a:-0}" -ge 3 ] 2>/dev/null && [ "${b:-0}" -ge 3 ] 2>/dev/null; then
    ok=yes
    break
  fi
  sleep 10
done

say "PRE-FLIGHT"
kubectl get deploy -n "$NS" k8s-selfheal-controller-manager
kubectl get pods -l 'app in (rollout-fixable-demo,rollout-unrecoverable-demo)'
echo
kubectl get deploy -n "$NS" k8s-selfheal-controller-manager \
  -o jsonpath='image: {.spec.template.spec.containers[0].image}{"\n"}'

if [ "$ok" = yes ]; then
  cat <<MSG

STAGED — controller 0/0, both workloads crash-looping.

Either pod may read Error or CrashLoopBackOff above; both mean the same crash
loop, and the controller detects it either way.

Your live command:
  kubectl scale -n $NS $MGR --replicas=1
MSG
else
  cat <<MSG

NOT READY — a workload has not restarted enough times yet. Give it 30s:
  kubectl get pods -l 'app in (rollout-fixable-demo,rollout-unrecoverable-demo)'
Both need RESTARTS of 3 or more.
MSG
  exit 1
fi
