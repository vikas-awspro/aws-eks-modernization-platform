# Architecture

## The three load-bearing decisions

1. **Amazon EKS as the unified container platform.** Kubernetes portability,
   Helm ecosystem, ArgoCD for GitOps, IRSA for per-pod IAM. ECS Fargate was
   considered and rejected on the service-mesh and GitOps requirements
   (ITDS §1.1).
2. **Aurora PostgreSQL Global Database as the OLTP backbone.** Synchronous
   6-way storage replication across 3 AZs; cross-region replication with sub-
   second lag enables a 15-minute RTO failover (NFR-A03, NFR-A04).
3. **Amazon EventBridge as the event backbone.** One bus per bounded domain
   decouples producers from consumers; schema registry enforces contracts;
   archive enables replay during incidents (FR-06).

## Layered architecture

![Logical architecture layers](AppMod_Logical_Architecture_Layers.png)

Each layer has a well-defined responsibility and a small surface area to the
layer above. The Helm chart and ArgoCD ApplicationSet enforce this: a service
deployed via the chart cannot, for example, set its own security context or
bypass the network policy.

## Platform overview

![Platform overview](AppMod_Diagram1_Platform_Overview.png)

External traffic → Route 53 → CloudFront / Global Accelerator → WAF →
API Gateway → ALB (VPC link) → NGINX Ingress Controller → service-mesh
sidecar → service pod. Each step adds an observability hop (X-Ray segment,
ALB access log, ingress controller access log, sidecar trace).

## VPC + data tier

![VPC + data detail](AppMod_Diagram2_VPC_Data_Detail.png)

Five subnet tiers across 3 AZs:

- **public** — ALB and NAT Gateway only.
- **private-app** — EKS On-Demand node groups (critical + standard services).
- **private-spot** — EKS Spot node group for batch + analytics workloads.
- **isolated-db** — Aurora + ElastiCache + RDS Proxy. No NAT, no internet route.
- **endpoint** — VPC Interface Endpoints (ECR, Secrets Manager, SQS, SSM, KMS,
  CloudWatch Logs, X-Ray, STS, ElasticFileSystem).

## How the pieces wire together

```
inventory/services.yaml          (25 services × {domain, stack, data_stores, sla, secrets})
       │
       ├─► terraform/modules/iam-irsa  → one IRSA role per service, policy
       │                                  scoped to its data_stores
       │
       ├─► terraform/modules/ecr       → one private repo per service
       │
       ├─► argocd/applicationsets      → one ArgoCD Application per service,
       │                                  consuming the shared Helm chart
       │                                  with overrides from
       │                                  services/<name>/deploy/values.yaml
       │
       └─► helm/microservice           → Deployment, Service, SA (IRSA
                                          annotation), HPA, PDB, NetworkPolicy,
                                          ServiceMonitor, OTEL sidecar
```

Adding a service is one inventory entry + one `services/<name>/` folder with
`Dockerfile`, code, and `deploy/values.yaml`. CI builds and pushes; ArgoCD
syncs.

## Multi-region active-passive

| Resource | Primary (ap-south-1) | Secondary (eu-west-1) |
|---|---|---|
| EKS cluster | `eks-platform-prod` (12 critical + 9 standard + 3 spot baseline) | `eks-platform-prod-dr` (2 baseline; Karpenter scales on failover) |
| Aurora PG | Writer (Global cluster primary) | Reader; promotable in < 1 minute |
| DynamoDB | Source tables | Global Tables replicas (auto-sync, sub-second) |
| ElastiCache | 3 shards × 3 nodes | 1 shard × 2 nodes (Global Datastore replica) |
| ECR | Push destination | Cross-region replication target |
| Route 53 | Health-check-failover record set with 60s TTL |  |

Failover steps (NFR-A03 — 15 minute RTO):

1. Aurora Global Database promotion (~1 min).
2. Update Route 53 alias to point at secondary ALB (~1 min including TTL).
3. Karpenter scales the DR cluster from 2 to ~24 nodes (~3 min).
4. ArgoCD ensures every Application is healthy on the DR cluster
   (~5 min for the slowest pod's startup probe).

## Decision log

A short list of the calls that shaped the design — full alternatives table is
in the ITDS.

- **Karpenter, not Cluster Autoscaler.** Karpenter provisions a node in ~60s
  vs ~3 min for Cluster Autoscaler; supports Spot consolidation; works with
  mixed instance families out of the box.
- **VPC Lattice + Istio for service mesh, not App Mesh.** App Mesh is in
  maintenance. VPC Lattice handles east-west L7 routing at the VPC level;
  Istio sidecars give mTLS and traffic-shaping for canaries.
- **EventBridge, not MSK.** MSK was rejected for the current event volume —
  operational overhead unjustified. EventBridge with schema registry + archive
  gives schema enforcement and event replay without managing Kafka.
- **One IAM role per service via IRSA, not a shared cluster role.** The
  `iam-irsa` Terraform module generates 25 roles, one per inventory entry,
  with policy actions taken from `data_stores`. A `product-catalog`
  compromise can't reach Aurora `payment` because the role doesn't have the
  ARN.
- **DynamoDB Global Tables for low-latency multi-region reads; Aurora Global
  Database for cross-region strong consistency.** Polyglot persistence — pick
  the right store per workload (ITDS §4).
