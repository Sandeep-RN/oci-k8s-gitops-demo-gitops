# oci-k8s-gitops-demo-gitops

Source of truth for the demo cluster. ArgoCD watches this repo and syncs it to
the single-node k3s cluster that serves `https://demo.sandeeprn.in`. The OKE
target served the site until 2026-11-12 and was destroyed on 2026-11-15 (issue
[#13](https://github.com/Sandeep-RN/oci-k8s-gitops-demo/issues/13)); its
manifests were removed in [#182](https://github.com/Sandeep-RN/oci-k8s-gitops-demo/issues/182).
Once ArgoCD runs, **nothing is applied by hand with
kubectl**: change manifests here and let ArgoCD sync.

> **Status (2026-12-10):** k3s serves
> [demo.sandeeprn.in](https://demo.sandeeprn.in/) with 12 ArgoCD Applications
> (the root `root-k3s` and 11 children). It runs:
> - k3s's bundled Traefik on the node's public IP through ServiceLB with
>   `externalTrafficPolicy: Local`, so there is no load balancer (ADR 0022);
> - cert-manager with a Let's Encrypt production certificate, and external-dns;
> - Sealed Secrets;
> - the link shortener with PostgreSQL (sealed credentials, token-gated link
>   creation);
> - kube-prometheus-stack with the redirect SLO and burn-rate alerts to Discord;
> - the in-cluster redirect probe, through the blackbox exporter;
> - nightly database backups to Object Storage;
> - the on-call assistant tenant at [ask.sandeeprn.in](https://ask.sandeeprn.in)
>   (AppProject `oncall`, ADR 0025), with its namespace cap in the separate
>   `oncall-assistant-guardrails` app (project `platform`).
>
> Operating the edge:
> [edge runbook](https://github.com/Sandeep-RN/oci-k8s-gitops-demo/blob/main/docs/runbooks/edge.md).

Part of a four-repo project. The
[architecture document](https://github.com/Sandeep-RN/oci-k8s-gitops-demo/blob/main/docs/architecture.md),
ADRs and the issue tracker live in
[oci-k8s-gitops-demo](https://github.com/Sandeep-RN/oci-k8s-gitops-demo);
application code and CI live in
[oci-k8s-gitops-demo-app](https://github.com/Sandeep-RN/oci-k8s-gitops-demo-app);
the AI on-call assistant's code lives in
[oncall-assistant](https://github.com/Sandeep-RN/oncall-assistant).

## Layout

```
apps/<name>/base               Kustomize base: Deployment, Services, PDB, Postgres StatefulSet,
                               backup CronJob, ServiceMonitor, SLO rules, Grafana dashboard
apps/<name>/overlays/k3s       Live cluster (ADR 0022): the Ingress for demo.sandeeprn.in, the HSTS
                               and rate-limit middlewares (per client, 20/s burst 40) and the k3s
                               storage settings
apps/oncall-assistant/         The on-call assistant tenant (ADR 0025): app, Postgres with pgvector
                               (a cache, no backup), DB role Job, nightly index CronJob; overlays/k3s
                               has ask.sandeeprn.in (/ask: 2/min per client) and the SealedSecrets.
                               Its cap (namespace, quota, LimitRange, PriorityClass) lives in
                               platform/oncall-assistant-guardrails, which the tenant cannot change
argocd/install                 ArgoCD, pinned upstream install (ArgoCD manages itself from here)
argocd/clusters/<cluster>/     root.yaml (app of apps) + apps/ (AppProject, Applications)
edge/<component>/              Helm values for cert-manager and external-dns (ADR 0020);
                               chart pinned in the cluster's Application
edge/traefik-k3s               A kustomization, unlike the other edge/ folders: a HelmChartConfig
                               for the chart k3s ships, the sealed public IP, a ServiceMonitor
platform/<addon>/              cluster add-ons and their sealed tokens (sealed-secrets,
                               cert-manager issuers, external-dns)
monitoring/kube-prometheus-stack/  Helm values (shared + per cluster); chart pinned in the cluster's monitoring app
monitoring/blackbox-exporter   Helm values for the blackbox exporter used by the redirect probe
monitoring/<cluster>/          objects the chart does not create (Grafana admin and Discord webhook SealedSecrets)
scripts/                       seal-link-tokens.sh, seal-cloudflare-token.sh,
                               seal-traefik-public-ip.sh, seal-oncall-secrets.sh and
                               seal-demo-tokens.sh (sealing needs no cluster access);
                               test-oncall-roles.sh (role SQL on a real Postgres, run in CI);
                               check-bump-scope.sh limits an automated image-bump PR to its one
                               image tag line (demo #282), tested by test-check-bump-scope.sh
tests/prometheus/              promtool unit tests for the alert rules (run in CI)
.github/workflows/             validate (kubeconform, Helm render, promtool, amtool), gitleaks
```

## Argo CD projects

An AppProject limits which repositories, namespaces and kinds an Application may
use: `demo` (the link shortener), `oncall` (the assistant) and `platform`
(controllers, edge config, the tenant's guardrails). Only the root and Argo CD's
own Application stay in the unrestricted `default`. The move of the other
platform apps into `platform` finished on 2026-12-08 (ADR 0028 in the demo repo;
demo [#282](https://github.com/Sandeep-RN/oci-k8s-gitops-demo/issues/282)).

The `validate` workflow pins all three projects, allows no other, and checks every
object an app renders (CRDs and Helm hooks included) against its project. So:

- **A chart upgrade adds a kind or namespace:** change the project file and its
  copy in `validate.yml` in the same pull request.
- **`platform` also lists kinds no manifest may ship** (Pod, ReplicaSet,
  StatefulSet, ControllerRevision, PersistentVolumeClaim): controllers create
  them, and Argo CD hides a child object, and its logs, unless the project allows
  its kind. CI refuses them in a platform app; Argo CD itself would not.
- **Moving an app to `platform`:** change `spec.project` and delete the app's name
  from `NOT_YET_MOVED` in `validate.yml`. Change nothing else in the Application:
  a different destination or path makes Argo CD prune what it deployed before,
  and a new name replaces the Application. To undo, revert the pull request.
- **A new app:** its file is `argocd/clusters/k3s/apps/<name>.yaml` and it names
  one of the three projects.

## Bootstrap a cluster (the only manual kubectl, once per cluster)

Restore the Sealed Secrets keys **first**: a controller that starts without
them makes a new key, and no sealed file in this repo would decrypt (ADR 0022).
Then:

```
kubectl apply --server-side -k argocd/install
kubectl apply -f argocd/clusters/k3s/root.yaml
```

The live root is `argocd/clusters/k3s/root.yaml`. The full steps, as
they were run on 2026-11-12, are in the
[k3s bootstrap runbook](https://github.com/Sandeep-RN/oci-k8s-gitops-demo/blob/main/docs/runbooks/k3s-bootstrap.md).

After that, every change, including ArgoCD upgrades, is a PR to this repo.
`--server-side` is required because ArgoCD's CRDs are too large for
client-side apply. The ArgoCD UI is reached only by `kubectl port-forward`
(ADR 0014).

## How changes flow

1. The app repo's CI builds an image and opens a tag-bump PR here (ADR 0009).
   Do not edit those image tags by hand.
2. The PR merges once the required `validate` check passes (ADR 0011).
   `validate` renders every overlay and the pinned Helm chart and checks them
   with kubeconform, unit-tests the alert rules with promtool, and checks the
   Alertmanager config and routing with amtool.
3. ArgoCD detects the change and syncs the cluster.

## Secrets

Only **SealedSecret** manifests may be committed, never plain Secrets (ADR
0006). Sealing keys are backed up outside this repo.

**Link-creation tokens** (ADR 0020): creating a link needs a named token;
redirects do not. All tokens are keys of one SealedSecret, `link-tokens` in
the overlay, mounted into the backend as one file per token. The live copy is
`apps/link-shortener/overlays/k3s/link-tokens-sealedsecret.yaml`. Add or rotate
with `scripts/seal-link-tokens.sh NAME...` (hidden prompt; values live in the
password manager); revoke by deleting the key (see the script header). Anything
that creates links (the demo repo's verify script) reads its token from the
`LINK_TOKEN` environment variable, never from a repo. A k6 load job is not built.

**On-call assistant** (ADR 0025): four SealedSecrets in
`apps/oncall-assistant/overlays/k3s`: the Groq API key and three database
roles (admin, indexer, read-only app). `scripts/seal-oncall-secrets.sh`
creates the missing ones: it asks only for the Groq key (hidden prompt) and
generates the database passwords, which are never shown or stored (the
database is a cache). Re-seal one by name to rotate it; the admin password
is the exception, see the script header. The read-only app role has one
exception (ADR 0003): it may insert into and update one table, `llm_usage`, the
daily LLM budget's ledger, and only inside an explicit READ WRITE transaction;
`scripts/test-oncall-roles.sh` proves that on a real Postgres.

**Demo tokens** (ADR 0003): a named token lifts the public share of the
assistant's daily LLM budget for its holder. The cluster holds only the SHA-256
of each token: all hashes are keys of one SealedSecret, `demo-tokens`, mounted
into the app as one optional file per token (the app starts before the first one
exists). Generate a token (`openssl rand -hex 32`), keep it in the password
manager, then `scripts/seal-demo-tokens.sh NAME...` (hidden prompt) hashes it
and seals only the hash. Revoke by deleting the key from the file: after the
merge, ArgoCD syncs within 1 to 5 minutes (it polls the repo), then the mount
refreshes within about a minute of the sync (3 to 16 s measured; four merges
in demo #218), with no restart.

**Cloudflare tokens** (ADR 0020): cert-manager and external-dns each have
their own token (Zone:DNS:Edit and Zone:Zone:Read on `sandeeprn.in` only).
Seal or rotate with `scripts/seal-cloudflare-token.sh cert-manager` or
`scripts/seal-cloudflare-token.sh external-dns` (hidden prompt).

**external-dns** owns `demo.sandeeprn.in` through a TXT record (owner id
`oci-demo-k3s` on k3s, set in `edge/external-dns/values-k3s.yaml`; it was
`oci-demo-oke` on OKE; prefix `edns-`). Never change either on a running
cluster: the existing records would be orphaned. The OKE Ingress was removed by
PR #59 on 2026-11-12, so the DNS records belong to k3s.

## Working here

- Install hooks once: `pip install pre-commit && pre-commit install`
  (gitleaks with custom OCI rules). CI also scans the full history with
  gitleaks, since `--no-verify` skips hooks. SealedSecret ciphertext is
  allowlisted narrowly in `.gitleaks.toml`.
- **This repo is public.** Never commit tokens, passwords, kubeconfig, OCIDs
  or public IPs.
