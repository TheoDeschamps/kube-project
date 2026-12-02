#!/usr/bin/env bash
# Offline checks for the infra GitOps repo. Builds each overlay exactly like
# ArgoCD does (kustomize build --enable-helm) and enforces the project rules:
#   - no unpinned chart version (__PIN_*) left
#   - manifests valid against Kubernetes 1.31 / CRD schemas
#   - every Deployment/DaemonSet/StatefulSet container has CPU+RAM requests+limits
#   - every resource carries app.kubernetes.io/part-of=kube-project
#   - every Ingress has TLS, a cert-manager issuer and a host under the cluster domain
# Usage: scripts/validate.sh [dir ...]   (default: cluster/apps + all overlays)
set -euo pipefail
cd "$(dirname "$0")/.."

export DOMAIN
DOMAIN=$(yq '.data.domain' cluster/shared/common/cluster-settings.yaml)
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
fail=0
report() { echo "FAIL [$1] $2"; fail=1; dir_fail=1; }

if [ "$#" -gt 0 ]; then
  targets=("$@")
else
  targets=(cluster/apps)
  for d in cluster/overlays/*/; do [ -d "$d" ] && targets+=("$d"); done
fi

if grep -rn '__PIN_' components cluster 2>/dev/null; then
  report repo "unpinned chart version placeholder(s) left"
fi

for dir in "${targets[@]}"; do
  dir=${dir%/}
  dir_fail=0
  # .yaml suffix: kubeconform silently ignores files without a YAML extension.
  out=$(mktemp --suffix=.yaml)
  if ! kustomize build --enable-helm "$dir" > "$out"; then
    report "$dir" "kustomize build failed"; continue
  fi
  kubeconform -strict -summary -ignore-missing-schemas -kubernetes-version 1.31.0 \
    -schema-location default -schema-location "$CRD_SCHEMAS" "$out" \
    || report "$dir" "schema validation failed"

  # `yq e` evaluates each document on its own; `yq ea` would merge all
  # documents into one stream and cross-combine fields across resources.
  missing=$(yq e -N 'select(.kind == "Deployment" or .kind == "DaemonSet" or .kind == "StatefulSet")
    | .metadata.name as $w | .spec.template.spec.containers[]
    | select(.resources.requests.cpu == null or .resources.requests.memory == null
             or .resources.limits.cpu == null or .resources.limits.memory == null)
    | $w + "/" + .name' "$out")
  [ -z "$missing" ] || report "$dir" "containers without full CPU/RAM requests+limits: $(echo $missing)"

  unlabeled=$(yq e -N 'select(.kind != null)
    | select(.metadata.labels."app.kubernetes.io/part-of" != "kube-project")
    | .kind + "/" + .metadata.name' "$out")
  [ -z "$unlabeled" ] || report "$dir" "resources without part-of=kube-project: $(echo $unlabeled)"

  badingress=$(yq e -N 'select(.kind == "Ingress")
    | select(.spec.tls == null
             or .metadata.annotations."cert-manager.io/cluster-issuer" == null
             or ([.spec.rules[].host | select(test("[.]" + strenv(DOMAIN) + "$") | not)] | length) > 0)
    | .metadata.name' "$out")
  [ -z "$badingress" ] || report "$dir" "Ingress without TLS/issuer/cluster-domain host: $(echo $badingress)"

  rm -f "$out"
  [ "$dir_fail" -eq 0 ] && echo "ok   $dir"
done
exit $fail
