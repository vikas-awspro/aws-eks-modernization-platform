# AWS Cloud Application Modernisation — Legacy Monolith to EKS Microservices

**End-to-end reference architecture for a legacy-monolith-to-cloud-native refactor on AWS — 25 microservices across 7 bounded domains on Amazon EKS, polyglot persistence (Aurora PostgreSQL Global Database + DynamoDB Global Tables + ElastiCache + Redshift + Neptune + OpenSearch), event-driven via EventBridge, GitOps via ArgoCD + GitHub Actions. Designed for a 2M+ user financial services platform with 99.99% SLA, PCI-DSS Level 1, 500K transactions/day, and a 15-minute multi-region RTO.**

![Amazon EKS](https://img.shields.io/badge/Amazon-EKS%201.29-FF9900?logo=amazoneks&logoColor=white)
![Aurora Global DB](https://img.shields.io/badge/Aurora-Global%20Database-336791?logo=postgresql&logoColor=white)
![DynamoDB](https://img.shields.io/badge/DynamoDB-Global%20Tables-4053D6?logo=amazondynamodb&logoColor=white)
![ElastiCache](https://img.shields.io/badge/ElastiCache-Redis%207-DC382D?logo=redis&logoColor=white)
![EventBridge](https://img.shields.io/badge/AWS-EventBridge-FF4F8B?logo=amazonaws&logoColor=white)
![API Gateway](https://img.shields.io/badge/AWS-API%20Gateway-FF4F8B?logo=amazonaws&logoColor=white)
![Karpenter](https://img.shields.io/badge/EKS-Karpenter-0F1689?logo=kubernetes&logoColor=white)
![ArgoCD](https://img.shields.io/badge/GitOps-ArgoCD-EF7B4D?logo=argo&logoColor=white)
![OpenTelemetry](https://img.shields.io/badge/Tracing-OpenTelemetry%20%E2%86%92%20X--Ray-425CC7?logo=opentelemetry&logoColor=white)
![Terraform](https://img.shields.io/badge/Terraform-%E2%89%A51.6-7B42BC?logo=terraform&logoColor=white)
![Region](https://img.shields.io/badge/Region-ap--south--1%20%2B%20eu--west--1-232F3E?logo=amazonaws&logoColor=white)
![Compliance](https://img.shields.io/badge/Compliance-PCI--DSS%20L1%20%C2%B7%20ISO%2027001-005571)

---

## Architecture

### Platform overview

![Platform overview](docs/AppMod_Diagram1_Platform_Overview.png)

External traffic flows Route 53 → CloudFront / Global Accelerator → WAF →
API Gateway → ALB (VPC link) → NGINX Ingress → service-mesh sidecar →
service pod. Each layer adds an observability hop (X-Ray segment, access
log, sidecar trace) without leaking blast radius outwards.

### VPC + data tier

![VPC + data detail](docs/AppMod_Diagram2_VPC_Data_Detail.png)

Five subnet tiers across three AZs — public (ALB, NAT), private-app (EKS
On-Demand), private-spot (EKS Spot), isolated-db (Aurora, ElastiCache, RDS
Proxy — no NAT, no internet route), endpoint (VPC Interface Endpoints).

### Logical layers

![Logical architecture layers](docs/AppMod_Logical_Architecture_Layers.png)

Each layer has a single responsibility and a small surface area to the next.
The Helm chart and ArgoCD ApplicationSet enforce this — a service can't, for
example, set its own pod security context or skip the network policy.

---

## What I designed vs. what I built

| What I designed (TRS + ITDS) | What I built (this repo) |
|---|---|
| 25 microservices across 7 bounded domains (identity, customer, product, payment, fraud, reporting, platform) — each independently deployable, owning its data, communicating via REST or async events. | [`inventory/services.yaml`](inventory/services.yaml) — single source of truth, validated against a JSON schema in CI. 25 services / 7 domains / 4 stacks (Go, Java Spring, Python FastAPI, Node.js) / 17 critical + 6 standard + 2 best-effort SLAs. |
| Amazon EKS 1.29 as the unified container platform with three node groups (on-demand critical, on-demand standard, Spot batch) plus a GPU pool for fraud ML, all node provisioning via Karpenter. | [`terraform/modules/eks`](terraform/modules/eks/) + [`terraform/modules/karpenter`](terraform/modules/karpenter/) — private API endpoint, KMS envelope encryption for Secrets, OIDC provider for IRSA, ADOT + CSI addons. Karpenter has its own SQS interruption queue + EventBridge rules for Spot interruption handling. |
| One IAM role per service via IRSA, with policies derived from the service's `data_stores` field — no shared cluster role, no wildcard ARNs. | [`terraform/modules/iam-irsa`](terraform/modules/iam-irsa/main.tf) — `for_each` over the inventory generates 25 IAM roles, each with an inline policy whose `Resource` block references exactly the DynamoDB tables, S3 buckets, SQS queues, and Secrets Manager secrets that service uses. A `product-catalog` role cannot read Aurora `payment` because the ARN isn't in the policy. |
| Aurora PostgreSQL Global Database with cross-region replication (sub-second lag), RDS Proxy for connection pooling, manage_master_user_password for KMS-encrypted credential rotation. | [`terraform/modules/aurora-global`](terraform/modules/aurora-global/) — module called twice: once in primary (creates the global cluster + writer), once in secondary (joins as reader). RDS Proxy provisioned per region with 90% connection-pool sizing. |
| Polyglot persistence — DynamoDB Global Tables for high-volume / low-latency workloads (sessions, product catalogue, audit trail); ElastiCache Redis for session store + API cache; per-domain CMK for KMS encryption. | [`terraform/modules/dynamodb`](terraform/modules/dynamodb/) takes a list of table specs and provisions tables with GSIs, streams, PITR, KMS, and replica regions for Global Tables. [`terraform/modules/elasticache`](terraform/modules/elasticache/) provisions Redis 7 cluster mode with at-rest + in-transit encryption. |
| One Helm chart consumed by all 25 services — Deployment, Service, ServiceAccount (with IRSA annotation), HPA, PodDisruptionBudget, NetworkPolicy, ServiceMonitor, and an OTEL collector sidecar. | [`helm/microservice/`](helm/microservice/) — 8-template chart with the standard probes, IMDSv2-required pod security context, restricted container security context, topology spread constraints, HPA scaling 1→50 with custom behaviour blocks, and ADOT collector sidecar exporting to X-Ray. |
| A reference microservice fully implemented so the Helm chart isn't theoretical — Go service backed by DynamoDB, OpenTelemetry instrumentation, distroless container image, health + ready probes. | [`services/product-catalog/`](services/product-catalog/) — Go 1.22 service with `aws-sdk-go-v2` for DynamoDB, OTEL tracer exporting OTLP gRPC to the sidecar collector, separate metrics port (9090), graceful shutdown on SIGTERM, 15 MB distroless image with provenance + SBOM attestations. |
| GitOps deployment — ArgoCD ApplicationSet generated from the service inventory; per-service Helm values overlay; auto-sync with self-heal and pruning. | [`argocd/applicationsets/`](argocd/applicationsets/) — `services.yaml` ApplicationSet reads `inventory/services.yaml` via the git file generator and fans out into one Application per service, each consuming the shared chart with overrides from `services/<name>/deploy/values.yaml`. |
| CI/CD — PR-time linting + unit tests + image scan + tfsec; merge-to-main triggers a build/push + an auto-PR that bumps the image tag in the Helm values, which ArgoCD picks up via GitOps. | [`.github/workflows/service-ci.yml`](.github/workflows/service-ci.yml) — matrix over changed services (path filter), Go test + Trivy fs scan + ECR push + automated values-bump PR. [`.github/workflows/terraform.yml`](.github/workflows/terraform.yml) — plan-on-PR with tfsec/tflint, apply-on-main env-gated, OIDC throughout. |
| Multi-region active-passive (ap-south-1 primary, eu-west-1 secondary) with 15-minute RTO and < 1 minute RPO. | [`terraform/environments/primary/`](terraform/environments/primary/) + [`secondary/`](terraform/environments/secondary/) — secondary reads primary's outputs via `terraform_remote_state` and joins the Aurora Global cluster as a reader. [`runbooks/dr_failover.md`](runbooks/dr_failover.md) walks through promotion + DNS cutover + EKS scale-up. |
| Observability — CloudWatch dashboard for cluster health, API Gateway latency p50/p95/p99 with SLO annotations, Aurora Global replica lag with 1s threshold; SNS-based paging via PagerDuty. | [`terraform/modules/observability`](terraform/modules/observability/) — 6-widget dashboard from `dashboard.json.tpl`, four baseline alarms (failed nodes, API 5xx, Aurora lag, X-Ray fault rate), SNS topic with PagerDuty HTTPS subscription. |

---

## Source documents

| Document | Purpose |
|---|---|
| [`docs/AppMod_TRS_Customer_Requirements.docx`](docs/AppMod_TRS_Customer_Requirements.docx) | Customer-issued Technical Requirements Specification — modernisation imperative, 25-service breakdown, functional + non-functional requirements (FR-01 → NFR-O05), acceptance criteria |
| [`docs/AppMod_ITDS_Infrastructure_Design.docx`](docs/AppMod_ITDS_Infrastructure_Design.docx) | Infrastructure Technical Design Specification — the design I authored for implementation: VPC layout, EKS cluster config, node groups, IAM, namespace map, data tier sizing |
| [`docs/AppMod_Diagram1_Platform_Overview.png`](docs/AppMod_Diagram1_Platform_Overview.png) | End-to-end platform diagram (embedded above) |
| [`docs/AppMod_Diagram2_VPC_Data_Detail.png`](docs/AppMod_Diagram2_VPC_Data_Detail.png) | VPC tiers + data layer detail (embedded above) |
| [`docs/AppMod_Logical_Architecture_Layers.png`](docs/AppMod_Logical_Architecture_Layers.png) | Layered logical architecture (embedded above) |
| [`docs/architecture.md`](docs/architecture.md) | Markdown architecture overview — decisions, wiring, multi-region pattern |
| [`runbooks/dr_failover.md`](runbooks/dr_failover.md) | 15-minute RTO failover runbook |
| [`runbooks/deploy_rollback.md`](runbooks/deploy_rollback.md) | Deploy + rollback procedures, canary bake-time SLOs, common failure modes |

---

## Key decisions

A handful of non-obvious calls were made early — these shaped the rest of the
design.

- **One Helm chart, 25 consumers.** The opposite — one chart per service — is
  initially faster but rots: every "we should enforce IMDSv2 on all pods" or
  "every service must export Prometheus metrics" becomes 25 PRs. With a
  single shared chart, the policy lives in the template; services supply
  only what's actually unique to them (image, IRSA role ARN, resource
  envelope, env vars). The constraint is enforced socially (services that
  need an exception go through a chart-extension PR rather than a fork) and
  structurally (the ApplicationSet always points at `helm/microservice`).

- **Inventory YAML drives everything else.** Service IAM roles, ECR
  repositories, ArgoCD Applications, namespace assignments, IRSA trust
  policies, even the dashboard widget search expressions — all generated
  from `inventory/services.yaml`. Adding service #26 is a one-file edit
  validated by the inventory schema check, not a six-PR rollout across
  Terraform + Helm + ArgoCD + CI. The alternative — Terraform defines
  services in `.tf`, K8s defines them in YAML, CI defines them in workflow
  matrices — drifts the moment three teams touch it simultaneously.

- **IRSA policies derived from `data_stores`, not hand-written.** Each
  service's IAM policy is generated from its declared data stores in the
  inventory. The `iam-irsa` module's `per_service_statements` local turns a
  `{type: dynamodb, name: ProductCatalogue}` entry into an IAM statement
  whose `Resource` is the exact table ARN. Manually maintaining 25 inline
  policies is a recipe for wildcard creep ("just make it `*` for now");
  generating them from a structured field makes the wildcard impossible.

- **EKS API endpoint private-only.** The default EKS configuration exposes
  the Kubernetes API server to the public internet (with IAM authentication
  in front of it). Most clusters run this way and most are fine — but for a
  PCI-DSS Level 1 platform, the smaller attack surface of a private endpoint
  is worth the operational cost (`kubectl` access requires the VPN or a
  bastion). The `endpoint_public_access = false` flag in
  `terraform/modules/eks/main.tf` is non-negotiable for this design.

- **`aws-iopt1` Aurora storage type.** The default `aurora` storage charges
  per-I/O; I/O-Optimized charges a flat 30% premium but eliminates I/O
  billing. For services like Payment that drive bursty I/O (500K
  transactions/day with month-end peaks), I/O-Optimized is cheaper above
  ~25% I/O utilisation — and it removes a class of latency surprises during
  load spikes. The `terraform/modules/aurora-global` module sets this by
  default; flip it back to `aurora` for low-throughput dev clusters.

- **OTEL collector as a sidecar, not a DaemonSet.** A DaemonSet shares one
  collector per node across every pod — simpler to deploy but couples blast
  radius: a noisy service can fill the collector's queue and starve quieter
  pods on the same node. A sidecar gives each pod its own collector with
  its own resource envelope (50m / 64Mi requests). The trade-off is per-pod
  cost; the win is predictable trace export latency.

---

## Acceptance criteria coverage

| AC | Requirement | Covered by |
|----|-------------|------------|
| AC-01 | All 25 microservices deployed on EKS, healthy | ArgoCD ApplicationSet generates one Application per inventory row; auto-sync + self-heal |
| AC-02 | API p95 ≤ 200ms under 2× average load | OTEL tracing → X-Ray; SLO annotations on dashboard p95/p99 widgets; HPA scales to maintain throughput |
| AC-03 | 99.99% availability over 30 days | PDB `minAvailable: 50%`, topology spread constraints, multi-AZ node groups, Aurora 6-way storage |
| AC-04 | Zero CRITICAL/HIGH CVEs in ECR images | Trivy scan in CI fails the build on HIGH+ findings; ECR Inspector enhanced scanning |
| AC-05 | Code merge → prod available in < 20 min | service-ci.yml runs 4–8 min; auto-PR + ArgoCD sync < 5 min |
| AC-06 | HPA scales 3→20 pods in < 2 min | HPA `scaleUp.policies` allows 4 pods OR 100% per minute |
| AC-07 | 15-minute RTO regional failover | [`runbooks/dr_failover.md`](runbooks/dr_failover.md) — Aurora promotion ~1m, DNS cutover ~1m, K8s scale ~3m |
| AC-08 | End-to-end X-Ray trace visible | OTEL sidecar exports OTLP → ADOT collector → X-Ray; trace propagation in middleware |
| AC-09 | TCO ≤ 60% of legacy on-prem | Spot node group for batch + analytics; Karpenter Spot consolidation; Aurora I/O-Optimized; DynamoDB on-demand |
| AC-10 | PCI-DSS Level 1 SAQ — no failing controls | Private API endpoint, no public IPs on nodes, mTLS east-west, IRSA per service, KMS CMK per domain, immutable image tags, audit logs to S3 with Object Lock |

---

## Repository layout

```
aws-eks-modernization-platform/
├── inventory/
│   └── services.yaml            Single source of truth — 25 services × {domain, stack, data_stores, sla, secrets}
├── terraform/
│   ├── modules/
│   │   ├── network/             VPC + 5 subnet tiers × 3 AZs + endpoints
│   │   ├── eks/                 EKS 1.29 cluster + 3 node groups + OIDC + KMS
│   │   ├── karpenter/           Controller IRSA + SQS interruption queue
│   │   ├── iam-irsa/            One IAM role per service, derived from inventory
│   │   ├── aurora-global/       Aurora PG Global Database (writer/reader)
│   │   ├── dynamodb/            Tables + GSIs + Streams + Global Tables
│   │   ├── elasticache/         Redis 7 cluster mode + Multi-AZ
│   │   ├── api-gateway/         HTTP API + VPC link + WAF + JWT authoriser
│   │   ├── eventbus/            Per-domain EventBridge bus + DLQ + archive
│   │   ├── ecr/                 Per-service repo + Inspector + cross-region replication
│   │   └── observability/       Dashboard + alarms + SNS pager
│   └── environments/
│       ├── primary/             ap-south-1 — full stack + Aurora writer
│       └── secondary/           eu-west-1 — DR cluster + Aurora reader
├── helm/
│   ├── microservice/            Shared chart — all 25 services consume this
│   └── argocd-bootstrap/        One-shot bootstrap script for cluster addons
├── argocd/
│   └── applicationsets/         AppProject + ApplicationSet (inventory-driven)
├── services/
│   └── product-catalog/         Reference Go microservice — full implementation
├── scripts/
│   └── validate_inventory.py    JSON-schema check for inventory/services.yaml
├── docs/                        TRS + ITDS + 3 architecture PNGs + markdown
├── runbooks/                    DR failover + deploy/rollback procedures
└── .github/workflows/           service-ci · terraform · inventory schema
```

---

## Quick start

<details>
<summary>30-second overview — full walk-through in <a href="helm/argocd-bootstrap/README.md">helm/argocd-bootstrap/README.md</a></summary>

```bash
# 1. Bootstrap state backend (one-time, in the platform account)
aws s3api create-bucket --bucket eks-platform-tfstate-prod \
  --region ap-south-1 --create-bucket-configuration LocationConstraint=ap-south-1
aws dynamodb create-table --table-name eks-platform-tfstate-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST --region ap-south-1

# 2. Apply primary region — VPC, EKS, Karpenter, IRSA, data tier, API GW, ECR
cd terraform/environments/primary
terraform init && terraform plan -out=primary.tfplan && terraform apply primary.tfplan

# 3. Apply secondary region — DR cluster + Aurora reader
cd ../secondary
terraform init && terraform plan -out=secondary.tfplan && terraform apply secondary.tfplan

# 4. Cluster bootstrap — namespaces, ArgoCD, Karpenter, ADOT, NGINX
cd ../../../helm/argocd-bootstrap
bash README.md   # the embedded shell script

# 5. ArgoCD fans out the 25 Applications from the ApplicationSet automatically.
#    Verify in argocd UI:
kubectl -n argocd port-forward svc/argocd-server 8443:443

# 6. Build + push the reference service to ECR
cd ../../services/product-catalog
docker buildx build --platform linux/amd64 -t $ECR/product-catalog:$(git rev-parse --short HEAD) --push .

# 7. The auto-PR bumps the image tag in deploy/values.yaml; ArgoCD syncs.
#    Verify via the dashboard:
aws cloudwatch get-dashboard --dashboard-name Platform-prod
```

</details>

---

## License

[MIT](LICENSE).

---

## Author

**Vikas Jain** — Senior Cloud Architect
Modernisation patterns from delivering enterprise refactor programmes as an AWS Professional Services partner. Designed, built, and documented end-to-end.
