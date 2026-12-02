# Infra GitOps repository

Everything the cluster runs (except the application, see `app/`) is declared
here and reconciled by ArgoCD. Ansible (`infra/ansible`, role
`gitops-bootstrap`) only installs ArgoCD and a root Application; ArgoCD then
syncs `cluster/apps/`.

## Layout

- `components/<name>/` — generic, reusable kustomize bases (Helm charts are
  inflated with kustomize `helmCharts:`; ArgoCD runs `kustomize build --enable-helm`).
  Nothing cluster-specific here: hosts are written `<tool>.cluster-domain`.
- `cluster/shared/common/` — kustomize Component included by every overlay:
  project label, Let's Encrypt issuer switch, real domain (`cluster-settings.yaml`).
- `cluster/overlays/<name>/` — this cluster's instance of a component
  (+ its SealedSecrets).
- `cluster/apps/` — one ArgoCD Application per component, ordered by sync wave.

## Sync waves

| Wave | Components |
|---|---|
| -2 | sealed-secrets, local-path, efs-csi |
| -1 | traefik, cert-manager |
| 0 | cert-manager-issuers, argocd (self-managed) |
| 1 | headlamp |
| 2 | kube-prometheus-stack |
| 3 | loki, alloy |

## Validate before pushing

    scripts/validate.sh

## Add a component

1. `components/<name>/kustomization.yaml` (+ `values.yaml`), version pinned.
2. `cluster/overlays/<name>/kustomization.yaml` including `../../shared/common`.
3. `cluster/apps/<name>.yaml` (Application with its sync wave) and list it in
   `cluster/apps/kustomization.yaml`.
4. `scripts/validate.sh`, commit, push to `main`.

## Switch Let's Encrypt staging -> prod

Edit the issuer in `cluster/shared/common/kustomization.yaml`
(`letsencrypt-staging` -> `letsencrypt-prod`), validate, commit, push.

## Seal a secret

    kubectl create secret generic <name> -n <ns> --dry-run=client -o yaml --from-literal=<key>=<value> \
      | kubeseal --kubeconfig ../ansible/fetched/kubeconfig-tailscale \
          --controller-name sealed-secrets-controller --controller-namespace sealed-secrets -o yaml \
      > cluster/overlays/<component>/sealed/<name>.yaml
