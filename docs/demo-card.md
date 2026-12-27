# Demo card

Two phases. Nothing to edit, nothing to look up.

Four terminals: **1** tunnel · **2** W2 panel · **3** W3 panel · **4** your commands.

---

## SETUP — before anyone is watching (~5 min)

### Terminal 1 — the tunnel. Paste, then never touch it again.

```bash
while true; do ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ConnectTimeout=10 -L 6443:127.0.0.1:6443 azureuser@20.219.66.205; echo "tunnel dropped $(date -u +%H:%M:%SZ), reconnecting"; sleep 2; done
```

Silence means it is working. `address already in use` means one is already
running — close this terminal and carry on.

### Terminal 4 — stage both workloads (~4 min, all of it kubelet back-off)

```bash
cd ~/Desktop/projects/k8s-selfheal
./hack/demo/stage.sh
```

Wait for `STAGED`. Safe to re-run any time — it resets and rebuilds, so it is
also how you set up a second run. If it says the tunnel is down, fix Terminal 1
and run it again.

### Terminals 2 and 3 — the panels

```bash
cd ~/Desktop/projects/k8s-selfheal && ./hack/demo/panel.sh w2
```

```bash
cd ~/Desktop/projects/k8s-selfheal && ./hack/demo/panel.sh w3
```

Each prints its header and then nothing. Correct — the controller is off.

**Stop here until you are presenting.**

---

## DEMO — during (~6 min)

### 1 · Context — 40s, on the slide

> "It detects CrashLoopBackOff, fixes it from a two-action reversible
> allowlist, verifies the fix held for sixty seconds, and rolls back if it
> didn't."

Then: *"Everything after this is live on a real cluster."*

### 2 · The live moment — Terminal 4

```bash
kubectl scale -n k8s-selfheal-system deploy/k8s-selfheal-controller-manager --replicas=1
```

> "Two deployments are already failing. One has a good revision to go back to,
> the other doesn't. I'm starting the controller now — it has never seen
> either of them."

### 3 · Narrate the panels

| From scale-up | Panel | Line | Say |
|---|---|---|---|
| +20–90s | both | `DETECTED crash loop` | "Found both." |
| | W2 | `evidence collected  logBytes=0  events=13` | "Zero log bytes — this container dies silently. It's classified purely on Kubernetes events: a rollout happened immediately before the crash." |
| **~+110s** | W3 | `rollout_undo -> ROLLED_BACK  mttr=36s` | **"There's the one that matters. It applied a fix, watched for thirty seconds, the pod never became Ready — so it put the deployment back exactly as it was and recorded a failure. It did not claim success."** |
| **~+130s** | W2 | `rollout_undo -> RECOVERED  mttr=1m12s` | "And that one genuinely recovered. Seventy-two seconds, sixty of which are the verification window — we wait on purpose." |
| ~+4m | W3 | `*** EXHAUSTED ***` | Don't wait for it; use step 4. |

Measured on this cluster today. Detection drifted between +20s and +90s across
runs depending where each pod sat in its back-off cycle, so say "within about a
minute" rather than a number.

**The rollback lands first. Lead with it — it is the contribution.**

### 4 · Knowing when to stop — Terminal 4

Do not wait four minutes for `exhausted` live.

> "If I let that run, it tries three times and then stops permanently — just
> under five minutes end to end, so here it is from an archived run."

```bash
python3 -c "
import json
for l in open('runs/C1-01/audit.jsonl'):
    d = json.loads(l)
    if d['state'] in ('LOGGED','CLOSED') and 'unrecoverable' in d.get('pod',''):
        print('attempt', d['attemptNumber'], ' ', d['result'])"
```

```
attempt 1   rolled_back
attempt 2   rolled_back
attempt 3   rolled_back
attempt 3   exhausted
```

> "Three attempts, then `exhausted`, then silence — permanently, until a human
> changes the deployment. I verified that by leaving one running for four hours
> and forty-three minutes while the pod kept crash-looping. It never touched it
> again."

### 5 · Why we measure a baseline — Terminal 4

```bash
kubectl scale -n k8s-selfheal-system deploy/k8s-selfheal-controller-manager --replicas=0
kubectl apply -f hack/manifests/w1-transient.yaml
kubectl get pods -l app=w1-transient -w
```

Crashes, restarts, then `1/1 Running` at ~45s with the controller **off**.
Ctrl-C.

> "Kubernetes fixed that one by itself. So if we only measured with our
> controller running, we couldn't tell which recoveries were ours. That's why
> every injection ran twice — controller on and controller off — and we report
> recovery net of the baseline."

If asked whether the controller helps W1: **it makes it worse.** W1 counts
restarts in scratch storage that dies with the pod, so `restart_pod` resets the
counter. Enabled arm recovered at 121–128s, disabled at 99–104s. That is a
finding about the limits of blunt remediation, and the control arm is what
exposed it.

### 6 · Numbers — Terminal 4

```bash
python3 hack/experiment/results.py --runs-dir sage-final-runs --md-out /tmp/results.md
cat /tmp/results.md
```

> "Twenty-eight runs. Five of five unrecoverable incidents terminated instead
> of looping. Rollback fired on twenty of twenty-five attempts — eighty
> percent. Attributable recovery on the fixable deploy is plus a hundred
> percentage points against a controller-off baseline."

Never claim priority over ARBITER, and never say either comparator "has no
recovery mechanism" — Wiesinger retries, ARBITER has a monitor. Say precisely
what is missing instead.

---

## If it breaks

Say it without apologising for the cluster:

> "What should happen here is X. The cluster's being slow — here's the recorded
> run while it catches up."

| Symptom | Fix |
|---|---|
| `connection refused` | Terminal 1. Mid-reconnect → wait 2s, retry. Looping → `ssh azureuser@20.219.66.205 uptime` |
| A panel stops updating | Ctrl-C, re-run the same command. It re-syncs from the full log |
| Nothing detected after 90s | `kubectl get pods -n k8s-selfheal-system` — is the controller actually up? |
| Controller won't start, `permission denied` on the audit file | Something created it as root; the manager is UID 65532. `kubectl exec -n k8s-selfheal-system audit-reader -- rm -f /audit/audit.jsonl` then `kubectl rollout restart -n k8s-selfheal-system deploy/k8s-selfheal-controller-manager` |
| Need a second run | `./hack/demo/stage.sh` again, ~4 min |

## Numbers to have in your mouth

| | |
|---|---|
| W2 recovery | **1m12s** — 60s of it the verification window |
| W3 rollback | **~36s per attempt** |
| Full exhaust | **~4m** — three attempts |
| Silence after exhausting | **4h43m**, while the pod kept crash-looping |
| W1 unaided | **~45s** |
| Readiness timeout / stability window | **30s / 60s** — chosen a priori, not tuned |
