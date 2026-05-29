# Cluster bootstrap

Run **once** after `terraform apply` against the primary environment completes.
Provisions the cluster-level workloads that ArgoCD itself depends on:

1. Namespaces (one per bounded domain) with labels for `NetworkPolicy` matching.
2. ArgoCD (via the official Helm chart) — installed in the `argocd` namespace
   with HA enabled.
3. AWS Load Balancer Controller — IRSA role provisioned by Terraform; install
   via Helm here.
4. Karpenter — IRSA role provisioned by Terraform; install via Helm here.
5. ADOT (AWS Distro for OpenTelemetry) Collector as a DaemonSet — host-level
   metrics + traces to X-Ray and CloudWatch.
6. NGINX Ingress Controller — fronts the platform ALB.

After this completes, apply [`argocd/applicationsets/project.yaml`](../../argocd/applicationsets/project.yaml)
and [`services.yaml`](../../argocd/applicationsets/services.yaml). ArgoCD will
then fan out into one Application per row of `inventory/services.yaml`.

## One-shot bootstrap script

```bash
#!/usr/bin/env bash
set -euo pipefail

REGION="${AWS_REGION:-ap-south-1}"
CLUSTER=$(terraform -chdir=../../terraform/environments/primary output -raw cluster_name)
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)

aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION"

# 1. Namespaces with labels
for ns in argocd identity customer product payment fraud reporting platform monitoring karpenter; do
    kubectl apply --server-side -f - <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: $ns
  labels:
    name: $ns
EOF
done

# 2. ArgoCD
helm repo add argo https://argoproj.github.io/argo-helm
helm upgrade --install argocd argo/argo-cd \
    --namespace argocd --version 6.7.18 \
    --set controller.replicas=2 \
    --set server.replicas=2 \
    --set repoServer.replicas=2 \
    --set redis-ha.enabled=true \
    --wait

# 3. AWS Load Balancer Controller
helm repo add eks https://aws.github.io/eks-charts
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller \
    --namespace kube-system \
    --set clusterName="$CLUSTER" \
    --set region="$REGION" \
    --set vpcId="$(terraform -chdir=../../terraform/environments/primary output -raw vpc_id 2>/dev/null || echo)" \
    --set serviceAccount.create=true \
    --set serviceAccount.annotations."eks\.amazonaws\.com/role-arn"="arn:aws:iam::${ACCOUNT}:role/aws-load-balancer-controller-${CLUSTER}" \
    --wait

# 4. Karpenter
helm upgrade --install karpenter oci://public.ecr.aws/karpenter/karpenter \
    --namespace karpenter --version 0.37.0 \
    --set settings.clusterName="$CLUSTER" \
    --set settings.interruptionQueue="$(terraform -chdir=../../terraform/environments/primary output -raw karpenter_queue)" \
    --set serviceAccount.annotations."eks\.amazonaws\.com/role-arn"="$(terraform -chdir=../../terraform/environments/primary output -raw karpenter_role_arn)" \
    --wait

# 5. ADOT Collector DaemonSet
kubectl apply --server-side -f https://github.com/aws-observability/aws-otel-collector/releases/latest/download/adot-collector-eks-daemonset.yaml

# 6. NGINX Ingress
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
    --namespace ingress-nginx --create-namespace \
    --set controller.service.type=LoadBalancer \
    --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-type"=external \
    --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-scheme"=internet-facing \
    --wait

# 7. Apply ArgoCD project + ApplicationSet
kubectl apply --server-side -n argocd -f ../../argocd/applicationsets/project.yaml
kubectl apply --server-side -n argocd -f ../../argocd/applicationsets/services.yaml

echo "✓ Bootstrap complete. ArgoCD UI: kubectl -n argocd port-forward svc/argocd-server 8443:443"
```
