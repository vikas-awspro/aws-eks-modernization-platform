# Service deployment + rollback

## Standard deployment flow

1. Developer opens PR against `main`. CI builds the image, scans with Trivy,
   and produces an SBOM + provenance attestation (`.github/workflows/service-ci.yml`).
2. On merge: CI pushes the image to ECR tagged with the commit SHA and opens
   a follow-up PR that bumps `services/<name>/deploy/values.yaml` →
   `image.tag`.
3. That PR is auto-merged by a CODEOWNERS-approved bot once branch protection
   checks pass.
4. ArgoCD detects the values change on `main` and starts a sync. The Helm
   chart re-renders; `Deployment` is updated; rolling update begins per the
   `strategy` block.
5. PDB ensures ≥ 50% of pods stay available throughout. New pods must pass
   the `readinessProbe` before the controller marks the rollout progressed.

## Rollback options (from fastest to slowest)

### A. Revert the values-bump PR (recommended)

```bash
gh pr revert <values-bump-pr-number>
```

A new commit with the previous image tag lands on `main`. ArgoCD syncs to
that. **GitOps stays the source of truth.** Time-to-rollback: ~2 min for the
sync + rollout.

### B. ArgoCD rollback to a previous revision

```bash
argocd app history product-catalog
argocd app rollback product-catalog <revision-id>
```

This pins the Application to a prior `targetRevision`. The values file in
git **diverges** from the running state. Use only if revert (A) is blocked.
Time-to-rollback: ~1 min.

### C. Kubectl direct (break-glass only)

```bash
kubectl --context eks-platform-prod -n product rollout undo deployment/product-catalog
```

Bypasses ArgoCD. The next sync will fight you — set the Application to
`SyncPolicy: manual` first, or expect ArgoCD to revert your rollback.
Use only when (A) and (B) are unavailable.

## Canary deployments

The platform uses Istio sidecars; canary deploys are driven by
`VirtualService` weight changes. To shift 10% of traffic to a new version:

```yaml
spec:
  http:
    - route:
        - destination: { host: product-catalog, subset: stable }
          weight: 90
        - destination: { host: product-catalog, subset: canary }
          weight: 10
```

Bake-time SLOs (per service tier):

| Tier | Bake time | Auto-rollback trigger |
|------|-----------|----------------------|
| critical | 30 min | p99 latency > baseline + 20% OR error rate > 0.1% |
| standard | 10 min | p99 latency > baseline + 50% OR error rate > 1% |
| best_effort | 5 min  | error rate > 5% |

Auto-rollback is enforced by an Argo Rollouts AnalysisTemplate (not shown
here — lives in `argocd/applicationsets/rollout-templates/`).

## Database migrations

DB schema changes are **separate** from application deploys (TRS §4.2 — Flyway).
Order of operations is enforced by the migration job's order:

1. Migration job runs (CI; Flyway; backward-compatible additive changes only).
2. New app version deploys.
3. After cleanup of the old code path, a second migration removes deprecated
   columns.

Never deploy an app version that depends on a migration that hasn't run yet.

## Common failure modes

| Symptom | Cause | Fix |
|---------|-------|-----|
| Pod stuck in `ImagePullBackOff` | IRSA role missing `ecr:GetAuthorizationToken` | Re-apply `terraform apply -target=module.irsa` |
| `RolloutBlocked` — PDB | Replica count too low to satisfy `minAvailable: 50%` | Scale up before rolling, or relax PDB temporarily |
| Readiness probe failing on first pod | Service waiting for downstream that's not deployed yet | Sync the dependency first; ArgoCD sync-wave annotation |
| OOMKilled minutes after deploy | New version has a memory leak | Revert per (A); open incident; profile heap dump |
| Aurora write spike post-deploy | New query is full-scan | Revert; add index in a follow-up migration |
