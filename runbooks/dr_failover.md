# DR failover — ap-south-1 → eu-west-1

Implements NFR-A03 (15-minute RTO) and NFR-A04 (≤ 1 minute data loss).

## When to invoke

- `AuroraGlobalDBReplicationLag` alarm fires AND primary region API health
  check is down for ≥ 5 minutes; OR
- Manual call by the on-call Cloud Architect after a regional incident
  declared by AWS or by infrastructure team.

## Decision authority

Failover is a one-way operation until the original primary is re-promoted.
Authority: **on-call Cloud Architect** with explicit confirmation from the
Engineering Director (recorded in #incidents).

## Pre-failover checks (T-0 to T-2 min)

| Check | Expected | Command |
|-------|----------|---------|
| Aurora Global replica lag (secondary) | < 5 s | `aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name AuroraGlobalDBReplicationLag --dimensions Name=DBClusterIdentifier,Value=platform-prod-global-eu-west-1 --statistic Average --period 60 --start-time $(date -u -d '5 min ago' +%s) --end-time $(date -u +%s)` |
| Secondary cluster healthy | All 25 ArgoCD Apps `Healthy` | `argocd app list --grpc-web -o wide` |
| DynamoDB Global Tables replicas active | All in `ACTIVE` | `aws dynamodb describe-table --table-name ProductCatalogue --region eu-west-1 --query 'Table.Replicas'` |
| Route 53 health check on primary | Failing | `aws route53 get-health-check-status` |

## Failover steps (T-2 to T-15 min)

### Step 1 — Promote Aurora secondary (T-2 to T-3 min)

```bash
aws rds failover-global-cluster \
  --global-cluster-identifier platform-prod-global \
  --target-db-cluster-identifier arn:aws:rds:eu-west-1:<acct>:cluster:platform-prod-global-eu-west-1
```

Wait for `Status=available`. Aurora promotes the eu-west-1 cluster from
reader to writer; this is **idempotent** and **non-destructive** but cannot
be undone without a separate promote-back operation.

### Step 2 — DNS cutover (T-3 to T-4 min)

```bash
aws route53 change-resource-record-sets --hosted-zone-id Z... \
  --change-batch file://failover-to-eu-west.json
```

Where the change batch swaps the primary failover record's alias from
`platform-ap-south-1.elb.amazonaws.com` to `platform-eu-west-1.elb.amazonaws.com`.
60-second TTL means propagation completes in ~1 min.

### Step 3 — Scale up secondary EKS (T-4 to T-8 min)

Karpenter's NodePool already has `nodes.maxLimit: 30`. To accelerate scale-up:

```bash
kubectl --context eks-platform-prod-dr scale deployment -n product product-catalog --replicas=4
# … repeat for the other 24 services, or trigger via ArgoCD app sync with the
# pre-staged dr-scale-up override.
```

Or apply the pre-staged scale-up overlay:

```bash
kubectl --context eks-platform-prod-dr apply \
  -f argocd/applicationsets/dr-scale-up.yaml
```

### Step 4 — Verify (T-8 to T-15 min)

| Check | Expected |
|-------|----------|
| `GET https://api.platform.example.com/healthz` | 200 |
| ArgoCD Apps healthy | 25 / 25 |
| Aurora reads from secondary | Confirm new connections via RDS Proxy metrics |
| X-Ray service map | All services emitting traces from eu-west-1 |
| Payment service e2e probe | 200 from synthetic monitor |

## Post-failover (T+15 min onwards)

- Update incident channel with failover complete + outstanding gaps.
- Disable cross-region Aurora replication promotion in console to prevent
  double-promotion.
- Tag the original primary cluster for **read-only investigation only** —
  do not delete; it may be needed for forensic data extraction.
- Schedule failback runbook execution once primary is healthy.

## Rollback (failback to ap-south-1)

This is a planned operation, not a fire drill. Execute during a maintenance
window once the ap-south-1 region is fully restored. Steps:

1. Confirm ap-south-1 cluster + Aurora are healthy.
2. Re-establish global cluster: detach failed-over secondary, re-promote
   ap-south-1 cluster as writer.
3. Scale ap-south-1 EKS back to baseline.
4. Route 53 alias swap back.
5. Validate end-to-end same as failover Step 4.
