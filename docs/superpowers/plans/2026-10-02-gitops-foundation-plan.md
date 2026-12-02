# Sub-project 2 — GitOps Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Status:** IN PROGRESS — Tasks 1–16 done (2026-12-02): all offline work complete, only Task 17 (live rollout on AWS) remains; target Kubernetes 1.36. Tasks 1–16 are offline (files + local validation on
the operator PC "mother"); Task 17 is the only one that touches the AWS
cluster and needs a session where the VMs are up.

**Goal:** Turn the bare kubeadm cluster from sub-project 1 into a GitOps-managed platform: ArgoCD bootstrapped by Ansible, then Traefik (NodePort 80/443), cert-manager + Let's Encrypt, Sealed Secrets, local-path + EFS storage, Headlamp, kube-prometheus-stack (alerts to Discord) and Loki + Alloy — all reconciled from `infra/gitops/` in sync waves.

**Architecture:** A "phase 0" extends the sub-project 1 Ansible code (Tailscale inventory for mother, kubeadm config file, in-place reconfiguration of the live cluster, kubelet reservations, EFS directory). A new `gitops-bootstrap` role then performs the only imperative GitOps step: restore the Sealed Secrets key, `helm install` ArgoCD with the same chart/values ArgoCD later manages itself, and apply a root Application. The root Application points at `infra/gitops/cluster/apps/` (one ArgoCD Application per component, ordered by sync-wave), each pointing at an overlay in `infra/gitops/cluster/overlays/<name>` that wraps a generic, reusable kustomize base in `infra/gitops/components/<name>` (Helm charts inflated via kustomize `helmCharts:`).

**Tech Stack:** Ansible (`kubernetes.core`, `community.general`, `ansible.posix`), kubeadm 1.36 (API `v1beta4`), ArgoCD, kustomize (`--enable-helm`), Helm 3, Traefik, cert-manager, Sealed Secrets, local-path-provisioner, aws-efs-csi-driver, Headlamp, kube-prometheus-stack, Loki, Grafana Alloy. Local validation: kustomize, kubeconform, yq (mikefarah v4), kubeseal.

**Spec:** [docs/superpowers/specs/2026-10-02-gitops-foundation-design.md](../specs/2026-10-02-gitops-foundation-design.md)

## Global Constraints

- Kubernetes **1.36** (kubeadm config API `kubeadm.k8s.io/v1beta4`) — revised 2026-12-02 from 1.31, which no maintained cert-manager supports (see the spec's "Révision du 2026-12-02"). Every chart version pinned must accept 1.36 (`kubeVersion` constraint in `Chart.yaml` empty or satisfied by 1.36.x) and, where the project publishes a support matrix, list 1.36.
- Nodes: Amazon Linux 2023 **arm64** (`t4g.medium`); every image used must be multi-arch (all charts below are).
- Operator machine = **PC fixe "mother"**, WSL clone `~/kube-project` (never run Ansible/ssh from `/mnt/d`). Fallback: `inventory/hosts.ini` run on kube-1 over SSM.
- Addresses: `kube1_private_ip: 10.0.0.49`, `kube1_tailscale_ip: 100.114.21.88`, `kube1_public_ip: 35.181.88.225`; kube-2 `10.0.0.80`, kube-3 `10.0.0.93`.
- Hostnames: `<tool>.35-181-88-225.sslip.io` — `argocd`, `headlamp`, `grafana`. Components write `<tool>.cluster-domain`; the cluster overlay substitutes the real domain.
- Let's Encrypt account e-mail: `theo.deschamps@epitech.eu`. Default issuer: `letsencrypt-staging` (switch to `letsencrypt-prod` is a one-line change in `cluster/shared/common/kustomization.yaml`).
- EFS: `fs-0830b546aab35a39b`, static provisioning only (instance role has no EFS API rights), `tls` mount option, project root `/mnt/efs/kube-project`.
- GitOps source: `https://github.com/TheoDeschamps/kube-project.git`, branch **`main`**. Commit flow: work on branch `feat/gitops-foundation` in `D:\Projet Kube`, merge it into `main` (before Task 17), then in WSL `git -C ~/kube-project pull winrepo main` → `git -C ~/kube-project push origin main`.
- No plaintext secret in Git: Sealed Secrets only. `infra/ansible/secrets/` and `infra/ansible/fetched/` stay gitignored.
- Every Deployment/DaemonSet/StatefulSet container has CPU **and** RAM requests **and** limits (CPU limits generous); every resource carries `app.kubernetes.io/part-of: kube-project`; every Ingress has `tls` + `cert-manager.io/cluster-issuer`. Enforced by `infra/gitops/scripts/validate.sh`.
- One replica for every infra tool. One namespace per component: `traefik`, `cert-manager`, `argocd`, `headlamp`, `monitoring`, `logging`, `sealed-secrets`, `local-path-storage`; efs-csi in `kube-system`.
- Sync waves: -2 sealed-secrets, local-path, efs-csi · -1 traefik, cert-manager · 0 cert-manager-issuers, argocd · 1 headlamp · 2 kube-prometheus-stack · 3 loki, alloy.
- Ansible tasks delegated to `localhost` always set `become: false` (mother's sudo needs a password).
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Deviations from the spec (decided while planning)

1. **Root Application** is a Jinja template inside the `gitops-bootstrap` role (`roles/gitops-bootstrap/templates/root-app.yaml.j2`) instead of `infra/gitops/bootstrap/root-app.yaml`: it injects `gitops_repo_url`/`gitops_revision` into every child Application through `spec.source.kustomize.patches`, so the Git source lives in **one** place (Ansible `group_vars`). No `infra/gitops/bootstrap/` directory.
2. **`infra/gitops/cluster/shared/common/`** (a kustomize *Component*) is added next to `apps/` and `overlays/`: it holds the project label, the issuer switch and the domain substitution used by every overlay.
3. **Resource measurement** uses Prometheus (PromQL) rather than `kubectl top` — metrics-server is not part of the spec, and kube-prometheus-stack already provides the data.
4. Phase 0 is split into two new roles, **`kubeadm-reconfigure`** (live control-plane migration) and **`kubelet-config`** (reservations on every node), rather than growing `kubeadm-init`.
5. Existing `delegate_to: localhost` tasks from sub-project 1 get `become: false` (needed to run from mother; harmless on kube-1).

## File Structure

```
.gitignore                                   (modify: ignore kustomize chart cache)
infra/ansible/
├── requirements.yml                         (modify: + kubernetes.core)
├── inventory/
│   ├── hosts-tailscale.ini                  (create: run from mother via Tailscale)
│   └── group_vars/all.yml                   (modify: kube1_* addresses, gitops_*)
├── playbooks/site.yml                       (modify: new plays/roles)
├── tests/
│   ├── check-localhost-become.sh            (create)
│   └── check-kubeadm-config.sh              (create)
└── roles/
    ├── kubeadm-init/                        (modify: config file, Tailscale kubeconfig)
    │   ├── tasks/main.yml
    │   └── templates/kubeadm-config.yaml.j2 (create)
    ├── kubeadm-join/tasks/main.yml          (modify: become: false on localhost)
    ├── kubeadm-reconfigure/tasks/main.yml   (create)
    ├── kubelet-config/{tasks,handlers}/main.yml (create)
    ├── efs-dirs/tasks/main.yml              (create)
    └── gitops-bootstrap/                    (create)
        ├── defaults/main.yml
        ├── tasks/main.yml
        └── templates/root-app.yaml.j2
infra/gitops/
├── README.md                                (create)
├── scripts/
│   ├── validate.sh                          (create)
│   └── testdata/bad/{kustomization,deployment,ingress}.yaml (create)
├── components/                              (generic, reusable bases)
│   ├── sealed-secrets/{kustomization,values}.yaml
│   ├── local-path/{kustomization.yaml,local-path-storage.yaml}
│   ├── efs-csi/{kustomization,values,storageclass}.yaml
│   ├── traefik/{kustomization,values}.yaml
│   ├── cert-manager/{kustomization,values}.yaml
│   ├── cert-manager-issuers/{kustomization,cluster-issuers}.yaml
│   ├── argocd/{kustomization,values}.yaml
│   ├── headlamp/{kustomization,values,admin-serviceaccount}.yaml
│   ├── kube-prometheus-stack/{kustomization,values}.yaml
│   ├── loki/{kustomization,values}.yaml
│   └── alloy/{kustomization,values}.yaml
└── cluster/                                 (specific to THIS cluster)
    ├── shared/common/{kustomization,cluster-settings}.yaml
    ├── apps/kustomization.yaml + one <name>.yaml Application per component
    └── overlays/<name>/kustomization.yaml (one per component;
        kube-prometheus-stack/sealed/*.yaml added in Task 17)
docs/superpowers/PROJECT-NOTES.md, infra/ansible/DISCOVERY.md,
infra/ansible/README.md, docs/superpowers/plans/2026-09-21-infra-bootstrap-plan.md (modify, Task 16)
```

## Component pinning procedure (used by Tasks 7–15)

Each component's `kustomization.yaml` is first written with a `__PIN_<NAME>__`
token in place of the chart version; `scripts/validate.sh` fails while any
token remains. To pin, from `~/kube-project/infra/gitops` on mother:

```bash
helm repo update
helm search repo <repo>/<chart> --versions | head -10
helm show chart <repo>/<chart> --version <candidate> | yq '.kubeVersion, .appVersion'
```

Pick the **highest non-prerelease version whose `kubeVersion` is empty or
accepts 1.36.x**, then replace the token, e.g.:

```bash
sed -i 's/__PIN_TRAEFIK__/<chosen-version>/' components/traefik/kustomization.yaml
```

Then check that every values key used in the task still exists in that
version (each task names the keys to check with `helm show values`).

---

### Task 1: Operator tooling on mother (WSL)

**Files:** none (workstation setup only).

**Interfaces:**
- Consumes: WSL Ubuntu on mother, clone `~/kube-project`.
- Produces: `kubectl`, `helm` (v3), `kustomize`, `kubeconform`, `yq` (mikefarah v4), `kubeseal`, `ansible-core` ≥ 2.15 on mother's PATH; Helm repos `argo`, `traefik`, `jetstack`, `sealed-secrets`, `efs-csi`, `headlamp`, `prometheus-community`, `grafana` added.

- [x] **Step 1: Check what is already installed**

```bash
for t in kubectl helm kustomize kubeconform yq kubeseal ansible; do printf '%-12s' "$t"; command -v "$t" || echo MISSING; done
```

- [x] **Step 2: Install the missing tools (official release sources, amd64)**

kubectl 1.31 from the Kubernetes apt repo (as done on 2026-10-02; moved to 1.36 by Task 9b Step 3):
```bash
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.31/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.31/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update && sudo apt-get install -y kubectl
```
Helm 3 (the `get-helm-3` script installs the latest v3):
```bash
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
```
kustomize:
```bash
curl -fsSL https://raw.githubusercontent.com/kubernetes-sigs/kustomize/master/hack/install_kustomize.sh | bash && sudo mv kustomize /usr/local/bin/
```
kubeconform:
```bash
curl -fsSL https://github.com/yannh/kubeconform/releases/latest/download/kubeconform-linux-amd64.tar.gz | sudo tar -xz -C /usr/local/bin kubeconform
```
yq (mikefarah, **not** the Python `yq`):
```bash
sudo curl -fsSL -o /usr/local/bin/yq https://github.com/mikefarah/yq/releases/latest/download/yq_linux_amd64 && sudo chmod +x /usr/local/bin/yq
```
kubeseal (replace `<v>` with the latest tag shown on https://github.com/bitnami-labs/sealed-secrets/releases, without the leading `v` in the file name):
```bash
curl -fsSL https://github.com/bitnami-labs/sealed-secrets/releases/download/v<v>/kubeseal-<v>-linux-amd64.tar.gz | sudo tar -xz -C /usr/local/bin kubeseal
```
ansible-core (if missing):
```bash
sudo apt-get install -y pipx && pipx install --include-deps ansible-core && pipx ensurepath
```

- [x] **Step 3: Add the Helm repositories used for pinning**

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo add traefik https://traefik.github.io/charts
helm repo add jetstack https://charts.jetstack.io
helm repo add sealed-secrets https://bitnami.github.io/sealed-secrets
helm repo add efs-csi https://kubernetes-sigs.github.io/aws-efs-csi-driver
helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update
```

- [x] **Step 4: Verify**

Run: `kubectl version --client && helm version --short && kustomize version && kubeconform -v && yq --version && kubeseal --version && ansible --version | head -1`
Expected: every command prints a version; `helm` shows `v3.x`; `yq` shows `mikefarah`.

No commit (nothing in the repo changes).

---

### Task 2: Tailscale inventory and decoupled kube-1 addresses

**Files:**
- Create: `infra/ansible/inventory/hosts-tailscale.ini`
- Create: `infra/ansible/tests/check-localhost-become.sh`
- Modify: `infra/ansible/inventory/group_vars/all.yml`
- Modify: `infra/ansible/roles/kubeadm-init/tasks/main.yml` (localhost tasks + Tailscale kubeconfig)
- Modify: `infra/ansible/roles/kubeadm-join/tasks/main.yml` (localhost task)

**Interfaces:**
- Consumes: existing roles from sub-project 1.
- Produces: group vars `kube1_private_ip`, `kube1_tailscale_ip`, `kube1_public_ip`, `control_plane_endpoint` (= `kube1_private_ip`); inventory `inventory/hosts-tailscale.ini` with groups `control_plane` (`kube-1`) and `workers` (`kube-2`, `kube-3`); file `fetched/kubeconfig-tailscale` written on the control machine by `kubeadm-init`.

- [x] **Step 1: Write the failing test**

`infra/ansible/tests/check-localhost-become.sh`:
```bash
#!/usr/bin/env bash
# Every task delegated to localhost must set `become: false`: the control
# machine (mother) has no passwordless sudo, so an inherited `become: true`
# would hang/fail there.
set -euo pipefail
cd "$(dirname "$0")/.."
offenders=$(yq ea -N '.. | select(tag == "!!map" and has("delegate_to")) | select(.delegate_to == "localhost" and .become != false) | .name' roles/*/tasks/*.yml)
if [ -n "$offenders" ]; then
  echo "FAIL: localhost-delegated tasks without 'become: false':"
  echo "$offenders"
  exit 1
fi
echo "OK: all localhost-delegated tasks set become: false"
```

- [x] **Step 2: Run it to verify it fails**

Run: `chmod +x infra/ansible/tests/check-localhost-become.sh && infra/ansible/tests/check-localhost-become.sh`
Expected: FAIL listing `Save the join command on the control machine` and `Read the join command from the control machine`.

- [x] **Step 3: Add `become: false` to the existing localhost tasks**

In `roles/kubeadm-init/tasks/main.yml`, task `Save the join command on the control machine`:
```yaml
- name: Save the join command on the control machine
  ansible.builtin.copy:
    content: "{{ kubeadm_join_command.stdout }}\n"
    dest: "{{ playbook_dir }}/../fetched/join-command.sh"
    mode: "0600"
  delegate_to: localhost
  become: false
```
In `roles/kubeadm-join/tasks/main.yml`, task `Read the join command from the control machine`:
```yaml
- name: Read the join command from the control machine
  ansible.builtin.slurp:
    src: "{{ playbook_dir }}/../fetched/join-command.sh"
  register: join_command_file
  delegate_to: localhost
  become: false
  when: not kubelet_conf.stat.exists
```

- [x] **Step 4: Append the Tailscale kubeconfig tasks to `roles/kubeadm-init/tasks/main.yml`** (after `Fetch kubeconfig to the control machine`)

```yaml
- name: Read admin.conf for the Tailscale kubeconfig
  ansible.builtin.slurp:
    src: /etc/kubernetes/admin.conf
  register: admin_conf

- name: Save a kubeconfig that reaches the API server over Tailscale
  ansible.builtin.copy:
    content: "{{ admin_conf.content | b64decode | regex_replace('server: https://\\S+', 'server: https://' ~ kube1_tailscale_ip ~ ':6443') }}"
    dest: "{{ playbook_dir }}/../fetched/kubeconfig-tailscale"
    mode: "0600"
  delegate_to: localhost
  become: false
```

- [x] **Step 5: Run the test to verify it passes**

Run: `infra/ansible/tests/check-localhost-become.sh`
Expected: `OK: all localhost-delegated tasks set become: false`

- [x] **Step 6: Decouple kube-1's addresses in `inventory/group_vars/all.yml`**

Replace the `control_plane_endpoint` line so the file reads:
```yaml
ansible_user: ec2-user
ansible_ssh_private_key_file: "{{ inventory_dir }}/../secrets/kube_project_id_ed25519"
kubernetes_minor_version: "1.36"
pod_network_cidr: "192.168.0.0/16"
calico_version: "v3.33.1"

# kube-1's addresses are kept apart on purpose: the cluster's own endpoint
# (private IP, reachable by every node) must not depend on whichever address
# Ansible uses to reach kube-1 (local, SSM, or Tailscale).
kube1_private_ip: "10.0.0.49"
kube1_tailscale_ip: "100.114.21.88"
kube1_public_ip: "35.181.88.225"
control_plane_endpoint: "{{ kube1_private_ip }}"
```

- [x] **Step 7: Create `inventory/hosts-tailscale.ini`**

```ini
# Run Ansible from the operator PC ("mother") through Tailscale:
#   ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml
# kube-1 is the only node on Tailscale; kube-2/kube-3 are reached through it.
# Fallback without Tailscale: inventory/hosts.ini, run on kube-1 itself (SSM).
[control_plane]
kube-1 ansible_host=100.114.21.88

[workers]
kube-2 ansible_host=10.0.0.80
kube-3 ansible_host=10.0.0.93

[workers:vars]
ansible_ssh_common_args='-o ProxyCommand="ssh -i {{ ansible_ssh_private_key_file }} -o StrictHostKeyChecking=accept-new -W %h:%p ec2-user@{{ kube1_tailscale_ip }}"'
```

- [x] **Step 8: Verify the inventory and the playbook syntax**

Run (from `~/kube-project/infra/ansible`):
```bash
ansible-inventory -i inventory/hosts-tailscale.ini --graph
ansible-inventory -i inventory/hosts-tailscale.ini --host kube-2 | yq -p json '.ansible_ssh_common_args'
ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml --syntax-check
ansible-playbook -i inventory/hosts.ini playbooks/site.yml --syntax-check
```
Expected: graph shows `control_plane: kube-1`, `workers: kube-2, kube-3`; kube-2's args contain `ProxyCommand`; both syntax checks print `playbook: playbooks/site.yml`.

- [x] **Step 9: Commit**

```bash
git add infra/ansible/inventory infra/ansible/tests/check-localhost-become.sh infra/ansible/roles/kubeadm-init/tasks/main.yml infra/ansible/roles/kubeadm-join/tasks/main.yml
git commit -m "infra(ansible): add Tailscale inventory for mother, decouple kube-1 addresses

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: kubeadm configuration file

**Files:**
- Create: `infra/ansible/roles/kubeadm-init/templates/kubeadm-config.yaml.j2`
- Create: `infra/ansible/tests/check-kubeadm-config.sh`
- Modify: `infra/ansible/roles/kubeadm-init/tasks/main.yml` (init from the config file)

**Interfaces:**
- Consumes: `control_plane_endpoint`, `kube1_private_ip`, `kube1_tailscale_ip`, `pod_network_cidr` (Task 2).
- Produces: `/etc/kubernetes/kubeadm-config.yaml` on kube-1 (rendered every run) — the single source of truth read by `kubeadm-reconfigure` (Task 4); contains `--service-node-port-range=80-32767`, `--bind-address=0.0.0.0` (controller-manager, scheduler), etcd `--listen-metrics-urls=http://0.0.0.0:2381`, kube-proxy `metricsBindAddress: 0.0.0.0:10249`, kubelet `systemReserved`/`kubeReserved`, empty taints.

- [x] **Step 1: Write the failing test**

`infra/ansible/tests/check-kubeadm-config.sh`:
```bash
#!/usr/bin/env bash
# Renders the kubeadm config template locally and checks the settings the
# GitOps foundation depends on.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp)
# Only the project variables: ansible_* connection settings (e.g. the SSH key
# path built from inventory_dir) are meaningless for a local render.
vars=$(mktemp --suffix=.yml)
yq 'with_entries(select(.key | test("^ansible_") | not))' inventory/group_vars/all.yml > "$vars"
# -i localhost,: an inline inventory, so ansible.cfg's default inventory (and
# its group_vars) is not loaded behind our back.
if ! log=$(ansible -i localhost, localhost -c local -m ansible.builtin.template \
    -a "src=roles/kubeadm-init/templates/kubeadm-config.yaml.j2 dest=$out" \
    -e @"$vars" 2>&1); then
  echo "FAIL could not render the template:"
  echo "$log"
  exit 1
fi
fail=0
check() { # description, yq expression, expected
  got=$(yq ea -N "$2" "$out")
  if [ "$got" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$got', want '$3'"; fail=1; fi
}
check "endpoint is the private IP" 'select(.kind=="ClusterConfiguration").controlPlaneEndpoint' "10.0.0.49:6443"
check "Tailscale IP in API server SANs" 'select(.kind=="ClusterConfiguration").apiServer.certSANs | contains(["100.114.21.88"])' "true"
check "NodePort range includes 80/443" 'select(.kind=="ClusterConfiguration").apiServer.extraArgs[] | select(.name=="service-node-port-range").value' "80-32767"
check "controller-manager metrics reachable" 'select(.kind=="ClusterConfiguration").controllerManager.extraArgs[] | select(.name=="bind-address").value' "0.0.0.0"
check "scheduler metrics reachable" 'select(.kind=="ClusterConfiguration").scheduler.extraArgs[] | select(.name=="bind-address").value' "0.0.0.0"
check "etcd metrics reachable" 'select(.kind=="ClusterConfiguration").etcd.local.extraArgs[] | select(.name=="listen-metrics-urls").value' "http://0.0.0.0:2381"
check "kube-proxy metrics reachable" 'select(.kind=="KubeProxyConfiguration").metricsBindAddress' "0.0.0.0:10249"
check "kube-1 never tainted" 'select(.kind=="InitConfiguration").nodeRegistration.taints | length' "0"
check "kubelet system reservation" 'select(.kind=="KubeletConfiguration").systemReserved.memory' "200Mi"
check "kubelet kube reservation" 'select(.kind=="KubeletConfiguration").kubeReserved.memory' "200Mi"
exit $fail
```

- [x] **Step 2: Run it to verify it fails**

Run: `chmod +x infra/ansible/tests/check-kubeadm-config.sh && infra/ansible/tests/check-kubeadm-config.sh`
Expected: non-zero exit — the template does not exist yet (`Could not find or access 'roles/kubeadm-init/templates/kubeadm-config.yaml.j2'`).

- [x] **Step 3: Create the template**

`infra/ansible/roles/kubeadm-init/templates/kubeadm-config.yaml.j2`:
```yaml
# Rendered by Ansible (role kubeadm-init). Single source of truth for the
# cluster's kubeadm settings: used by `kubeadm init` on a fresh cluster and by
# role kubeadm-reconfigure to bring an existing cluster in line.
apiVersion: kubeadm.k8s.io/v1beta4
kind: InitConfiguration
nodeRegistration:
  # kube-1 is "control plane + worker" (subject): never apply the
  # control-plane NoSchedule taint.
  taints: []
---
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
controlPlaneEndpoint: "{{ control_plane_endpoint }}:6443"
networking:
  podSubnet: "{{ pod_network_cidr }}"
apiServer:
  certSANs:
    - "{{ kube1_private_ip }}"
    # kubectl/helm from mother reach the API server through Tailscale.
    - "{{ kube1_tailscale_ip }}"
  extraArgs:
    # The security group only opens 80/443: Traefik's NodePort Service must
    # be allowed to use them.
    - name: service-node-port-range
      value: "80-32767"
# Expose control-plane metrics beyond localhost so Prometheus can scrape them
# (otherwise kube-prometheus-stack alerts fire permanently). These ports are
# not opened by the security group.
controllerManager:
  extraArgs:
    - name: bind-address
      value: "0.0.0.0"
scheduler:
  extraArgs:
    - name: bind-address
      value: "0.0.0.0"
etcd:
  local:
    extraArgs:
      - name: listen-metrics-urls
        value: "http://0.0.0.0:2381"
---
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
# Keep RAM/CPU aside for the OS and Kubernetes daemons (kube-1 also hosts
# workloads, so the API server and etcd must not be starved).
systemReserved:
  cpu: 100m
  memory: 200Mi
kubeReserved:
  cpu: 100m
  memory: 200Mi
---
apiVersion: kubeproxy.config.k8s.io/v1alpha1
kind: KubeProxyConfiguration
metricsBindAddress: "0.0.0.0:10249"
```

- [x] **Step 4: Run the test to verify it passes**

Run: `infra/ansible/tests/check-kubeadm-config.sh`
Expected: 10 `ok` lines, exit 0.

- [x] **Step 5: Use the config file in `roles/kubeadm-init/tasks/main.yml`**

Replace the `Run kubeadm init` task with:
```yaml
- name: Ensure /etc/kubernetes exists
  ansible.builtin.file:
    path: /etc/kubernetes
    state: directory
    mode: "0755"

- name: Render the kubeadm configuration
  ansible.builtin.template:
    src: kubeadm-config.yaml.j2
    dest: /etc/kubernetes/kubeadm-config.yaml
    mode: "0600"

- name: Run kubeadm init
  ansible.builtin.command: kubeadm init --config /etc/kubernetes/kubeadm-config.yaml --upload-certs
  when: not kubeadm_admin_conf.stat.exists
```

- [x] **Step 6: Syntax check**

Run: `cd infra/ansible && ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml --syntax-check`
Expected: `playbook: playbooks/site.yml`

- [x] **Step 7: Commit**

```bash
git add infra/ansible/roles/kubeadm-init infra/ansible/tests/check-kubeadm-config.sh
git commit -m "infra(ansible): drive kubeadm init from a config file (SANs, NodePort range, metrics, reservations)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: Reconfigure the live cluster (control plane, kubelets, taint)

**Files:**
- Create: `infra/ansible/roles/kubeadm-reconfigure/tasks/main.yml`
- Create: `infra/ansible/roles/kubelet-config/tasks/main.yml`
- Create: `infra/ansible/roles/kubelet-config/handlers/main.yml`
- Modify: `infra/ansible/playbooks/site.yml`

**Interfaces:**
- Consumes: `/etc/kubernetes/kubeadm-config.yaml` (Task 3); `kube1_tailscale_ip`.
- Produces: an existing cluster whose API server cert includes the Tailscale IP, whose static pods carry the new flags, whose `kubeadm-config`/`kubelet-config`/`kube-proxy` ConfigMaps match the file, every kubelet running with reservations, and no control-plane taint. Each step checks live state first, so a second run reports no change.

- [x] **Step 1: Create `roles/kubeadm-reconfigure/tasks/main.yml`**

```yaml
---
# Brings an EXISTING control plane in line with /etc/kubernetes/kubeadm-config.yaml.
# Every step inspects the live state first: on a freshly initialized cluster
# (or on a second run) nothing changes.

- name: Read the API server certificate SANs
  ansible.builtin.command: openssl x509 -in /etc/kubernetes/pki/apiserver.crt -noout -ext subjectAltName
  register: apiserver_sans
  changed_when: false

- name: Regenerate the API server certificate with the Tailscale IP
  when: kube1_tailscale_ip not in apiserver_sans.stdout
  block:
    - name: Move the current API server certificate and key aside
      ansible.builtin.command: "mv /etc/kubernetes/pki/{{ item }} /etc/kubernetes/pki/{{ item }}.bak"
      loop:
        - apiserver.crt
        - apiserver.key
      changed_when: true

    - name: Generate a new API server certificate from the kubeadm config
      ansible.builtin.command: kubeadm init phase certs apiserver --config /etc/kubernetes/kubeadm-config.yaml
      changed_when: true

    - name: Restart the API server container so it loads the new certificate
      ansible.builtin.shell: >
        set -o pipefail &&
        crictl --runtime-endpoint unix:///run/containerd/containerd.sock ps --name kube-apiserver -q
        | xargs -r crictl --runtime-endpoint unix:///run/containerd/containerd.sock stop
      args:
        executable: /bin/bash
      changed_when: true

- name: Check which static pod manifests lack the new flags
  ansible.builtin.command: "grep -qF -- '{{ item.flag }}' /etc/kubernetes/manifests/{{ item.file }}.yaml"
  loop:
    - { phase: "control-plane apiserver", file: kube-apiserver, flag: "--service-node-port-range=80-32767" }
    - { phase: "control-plane controller-manager", file: kube-controller-manager, flag: "--bind-address=0.0.0.0" }
    - { phase: "control-plane scheduler", file: kube-scheduler, flag: "--bind-address=0.0.0.0" }
    - { phase: "etcd local", file: etcd, flag: "--listen-metrics-urls=http://0.0.0.0:2381" }
  register: manifest_checks
  changed_when: false
  failed_when: manifest_checks.rc not in [0, 1]

- name: Regenerate the static pod manifests that are out of date
  ansible.builtin.command: "kubeadm init phase {{ item.item.phase }} --config /etc/kubernetes/kubeadm-config.yaml"
  loop: "{{ manifest_checks.results | selectattr('rc', 'equalto', 1) | list }}"
  loop_control:
    label: "{{ item.item.file }}"
  changed_when: true

- name: Wait for the API server to be ready again
  ansible.builtin.command: kubectl --kubeconfig /etc/kubernetes/admin.conf get --raw /readyz
  register: apiserver_ready
  until: apiserver_ready.rc == 0
  retries: 30
  delay: 10
  changed_when: false

- name: Read the cluster's stored kubeadm and kubelet configuration
  ansible.builtin.command: "kubectl --kubeconfig /etc/kubernetes/admin.conf -n kube-system get configmap {{ item }} -o yaml"
  loop:
    - kubeadm-config
    - kubelet-config
    - kube-proxy
  register: stored_configs
  changed_when: false

- name: Upload the kubeadm ClusterConfiguration (used by future joins/upgrades)
  ansible.builtin.command: kubeadm init phase upload-config kubeadm --config /etc/kubernetes/kubeadm-config.yaml
  when: "'service-node-port-range' not in stored_configs.results[0].stdout"
  changed_when: true

- name: Upload the kubelet configuration (picked up by role kubelet-config)
  ansible.builtin.command: kubeadm init phase upload-config kubelet --config /etc/kubernetes/kubeadm-config.yaml
  when: "'systemReserved' not in stored_configs.results[1].stdout"
  changed_when: true

- name: Re-apply the kube-proxy addon with the new metrics address
  ansible.builtin.command: kubeadm init phase addon kube-proxy --config /etc/kubernetes/kubeadm-config.yaml
  when: "'0.0.0.0:10249' not in stored_configs.results[2].stdout"
  register: kube_proxy_reapplied
  changed_when: true

- name: Restart kube-proxy so it reads the new configuration
  ansible.builtin.command: kubectl --kubeconfig /etc/kubernetes/admin.conf -n kube-system rollout restart daemonset kube-proxy
  when: kube_proxy_reapplied is changed
  changed_when: true

- name: Read control-plane node taints
  ansible.builtin.command: >
    kubectl --kubeconfig /etc/kubernetes/admin.conf get nodes
    -l node-role.kubernetes.io/control-plane -o jsonpath='{.items[*].spec.taints[*].key}'
  register: control_plane_taints
  changed_when: false

- name: Remove the control-plane NoSchedule taint (kube-1 is also a worker)
  ansible.builtin.command: >
    kubectl --kubeconfig /etc/kubernetes/admin.conf taint nodes
    -l node-role.kubernetes.io/control-plane node-role.kubernetes.io/control-plane:NoSchedule-
  when: "'node-role.kubernetes.io/control-plane' in control_plane_taints.stdout"
  changed_when: true
```

- [x] **Step 2: Create `roles/kubelet-config/tasks/main.yml`**

```yaml
---
# Applies the cluster-wide kubelet configuration (uploaded by kubeadm-init /
# kubeadm-reconfigure) on this node, if it is not already in effect.
- name: Check whether this kubelet already has the resource reservations
  ansible.builtin.command: grep -q systemReserved /var/lib/kubelet/config.yaml
  register: kubelet_reserved
  changed_when: false
  failed_when: kubelet_reserved.rc not in [0, 1]

- name: Pull the cluster kubelet configuration onto this node
  ansible.builtin.command: kubeadm upgrade node phase kubelet-config
  when: kubelet_reserved.rc == 1
  changed_when: true
  notify: Restart kubelet
```

- [x] **Step 3: Create `roles/kubelet-config/handlers/main.yml`**

```yaml
---
- name: Restart kubelet
  ansible.builtin.systemd:
    name: kubelet
    state: restarted
```

- [x] **Step 4: Wire the roles into `playbooks/site.yml`**

```yaml
---
- name: Prepare all nodes
  hosts: all
  become: true
  roles:
    - common
    - containerd
    - kube-pkgs

- name: Initialize and configure the control plane
  hosts: control_plane
  become: true
  roles:
    - kubeadm-init
    - calico
    - kubeadm-reconfigure

- name: Join worker nodes
  hosts: workers
  become: true
  roles:
    - kubeadm-join

- name: Apply the cluster kubelet configuration on every node
  hosts: all
  become: true
  roles:
    - kubelet-config
```

- [x] **Step 5: Verify (offline)**

Run (from `infra/ansible`):
```bash
ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml --syntax-check
tests/check-localhost-become.sh
```
Expected: `playbook: playbooks/site.yml`; `OK: all localhost-delegated tasks set become: false`. (Live behaviour is verified in Task 17.)

- [x] **Step 6: Commit**

```bash
git add infra/ansible/roles/kubeadm-reconfigure infra/ansible/roles/kubelet-config infra/ansible/playbooks/site.yml
git commit -m "infra(ansible): reconfigure live cluster in place (certs, flags, kubelet reservations, taint)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: EFS project directory

**Files:**
- Create: `infra/ansible/roles/efs-dirs/tasks/main.yml`
- Modify: `infra/ansible/playbooks/site.yml`

**Interfaces:**
- Consumes: the school's EFS mount at `/mnt/efs` on kube-1.
- Produces: directory `/mnt/efs/kube-project` (root for every static EFS PV: `fs-0830b546aab35a39b:/kube-project/<subdir>`).

- [x] **Step 1: Create `roles/efs-dirs/tasks/main.yml`**

```yaml
---
# The shared EFS (fs-0830b546aab35a39b) is mounted by the school on every node
# at /mnt/efs. Static PVs point at sub-directories of /kube-project, which
# must exist beforehand (no EFS API rights -> no dynamic access points).
- name: Check that the school's EFS mount is present
  ansible.builtin.command: findmnt -t nfs4 /mnt/efs
  register: efs_mount
  changed_when: false
  failed_when: false

- name: Fail clearly if /mnt/efs is not mounted
  ansible.builtin.assert:
    that: efs_mount.rc == 0
    fail_msg: "/mnt/efs is not an NFS mount on {{ inventory_hostname }} - check /etc/fstab (fs-0830b546aab35a39b) before going further."

- name: Create the project's root directory on the shared EFS
  ansible.builtin.file:
    path: /mnt/efs/kube-project
    state: directory
    mode: "0755"
```

- [x] **Step 2: Add the role to the control-plane play in `playbooks/site.yml`**

```yaml
- name: Initialize and configure the control plane
  hosts: control_plane
  become: true
  roles:
    - kubeadm-init
    - calico
    - kubeadm-reconfigure
    - efs-dirs
```

- [x] **Step 3: Verify**

Run: `cd infra/ansible && ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml --syntax-check`
Expected: `playbook: playbooks/site.yml`

- [x] **Step 4: Commit**

```bash
git add infra/ansible/roles/efs-dirs infra/ansible/playbooks/site.yml
git commit -m "infra(ansible): create the project root directory on the shared EFS

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 6: GitOps repository scaffold and validation harness

**Files:**
- Create: `infra/gitops/scripts/validate.sh`
- Create: `infra/gitops/scripts/testdata/bad/kustomization.yaml`, `deployment.yaml`, `ingress.yaml`
- Create: `infra/gitops/cluster/shared/common/kustomization.yaml`
- Create: `infra/gitops/cluster/shared/common/cluster-settings.yaml`
- Create: `infra/gitops/cluster/apps/kustomization.yaml`
- Create: `infra/gitops/README.md`
- Modify: `.gitignore`

**Interfaces:**
- Consumes: tools from Task 1.
- Produces: `scripts/validate.sh [dir ...]` (default: `cluster/apps` + every `cluster/overlays/*/`), exit 0 only if every build passes the project rules; kustomize Component `cluster/shared/common` (adds `app.kubernetes.io/part-of: kube-project`, sets `cert-manager.io/cluster-issuer` on every Ingress, replaces `cluster-domain` in `spec.rules.0.host` / `spec.tls.0.hosts.0` of every Ingress with `data.domain` of ConfigMap `cluster-settings`); `cluster/apps/kustomization.yaml` listing Applications (empty for now).

- [x] **Step 1: Write the validation harness**

`infra/gitops/scripts/validate.sh`:
```bash
#!/usr/bin/env bash
# Offline checks for the infra GitOps repo. Builds each overlay exactly like
# ArgoCD does (kustomize build --enable-helm) and enforces the project rules:
#   - no unpinned chart version (__PIN_*) left
#   - manifests valid against Kubernetes 1.36 / CRD schemas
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
  kubeconform -strict -summary -ignore-missing-schemas -kubernetes-version 1.36.0 \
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
```

- [x] **Step 2: Write a known-bad fixture (proves the checks bite)**

`infra/gitops/scripts/testdata/bad/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - deployment.yaml
  - ingress.yaml
```
`infra/gitops/scripts/testdata/bad/deployment.yaml`:
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: no-limits
spec:
  selector:
    matchLabels: {app: no-limits}
  template:
    metadata:
      labels: {app: no-limits}
    spec:
      containers:
        - name: app
          image: nginx
```
`infra/gitops/scripts/testdata/bad/ingress.yaml`:
```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: no-tls
spec:
  rules:
    - host: example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service: {name: no-limits, port: {number: 80}}
```

- [x] **Step 3: Create the shared cluster settings**

`infra/gitops/cluster/shared/common/cluster-settings.yaml`:
```yaml
# Cluster-specific values consumed by kustomize replacements. Never applied to
# the cluster (local-config). domain = kube-1's public IP with dashes +
# sslip.io; must match kube1_public_ip in infra/ansible/inventory/group_vars/all.yml.
apiVersion: v1
kind: ConfigMap
metadata:
  name: cluster-settings
  annotations:
    config.kubernetes.io/local-config: "true"
data:
  domain: 35-181-88-225.sslip.io
```
`infra/gitops/cluster/shared/common/kustomization.yaml`:
```yaml
# Included by every overlay: what is specific to THIS cluster and common to
# all components (project label, Let's Encrypt issuer, hostname domain).
apiVersion: kustomize.config.k8s.io/v1alpha1
kind: Component
resources:
  - cluster-settings.yaml
labels:
  - pairs:
      app.kubernetes.io/part-of: kube-project
    includeSelectors: false
    includeTemplates: true
patches:
  # Single switch between Let's Encrypt staging and prod for every Ingress.
  # Stay on staging while iterating/rebuilding (5 duplicate certs/week limit).
  - target:
      kind: Ingress
    patch: |-
      apiVersion: networking.k8s.io/v1
      kind: Ingress
      metadata:
        name: any
        annotations:
          cert-manager.io/cluster-issuer: letsencrypt-staging
replacements:
  # Components use "<tool>.cluster-domain" as host; swap in the real domain.
  - source:
      kind: ConfigMap
      name: cluster-settings
      fieldPath: data.domain
    targets:
      - select:
          kind: Ingress
        fieldPaths:
          - spec.rules.0.host
          - spec.tls.0.hosts.0
        options:
          delimiter: "."
          index: 1
```

- [x] **Step 4: Create the (empty) Application list**

`infra/gitops/cluster/apps/kustomization.yaml`:
```yaml
# One ArgoCD Application per component, ordered by the
# argocd.argoproj.io/sync-wave annotation. Applied by the root Application
# (created by Ansible role gitops-bootstrap).
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: []
```

- [x] **Step 5: Ignore kustomize's Helm chart cache**

Append to `.gitignore`:
```gitignore
infra/gitops/**/charts/
```

- [x] **Step 6: Run the harness on the bad fixture — must fail**

Run: `chmod +x infra/gitops/scripts/validate.sh && infra/gitops/scripts/validate.sh scripts/testdata/bad; echo "exit=$?"`
Expected: `FAIL [scripts/testdata/bad] containers without full CPU/RAM requests+limits: no-limits/app`, a `part-of` failure, an Ingress failure (`no-tls`), `exit=1`.

- [x] **Step 7: Run the harness on the real tree — must pass**

Run: `infra/gitops/scripts/validate.sh; echo "exit=$?"`
Expected: `ok   cluster/apps`, `exit=0`.

- [x] **Step 8: Write `infra/gitops/README.md`**

```markdown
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
```

- [x] **Step 9: Commit**

```bash
git add .gitignore infra/gitops
git commit -m "infra(gitops): scaffold GitOps repo with shared cluster component and validation harness

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 7: Sealed Secrets (wave -2)

**Files:**
- Create: `infra/gitops/components/sealed-secrets/kustomization.yaml`, `values.yaml`
- Create: `infra/gitops/cluster/overlays/sealed-secrets/kustomization.yaml`
- Create: `infra/gitops/cluster/apps/sealed-secrets.yaml`
- Modify: `infra/gitops/cluster/apps/kustomization.yaml`

**Interfaces:**
- Consumes: `cluster/shared/common` (Task 6).
- Produces: controller Deployment `sealed-secrets-controller` in namespace `sealed-secrets` (kubeseal flags `--controller-name sealed-secrets-controller --controller-namespace sealed-secrets`); its key Secrets carry label `sealedsecrets.bitnami.com/sealed-secrets-key`. Application template reused by Tasks 8–15 (same shape, different name/wave/namespace/path).

- [x] **Step 1: Write the base with an unpinned version (test fails)**

`components/sealed-secrets/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: sealed-secrets
helmCharts:
  - name: sealed-secrets
    repo: https://bitnami.github.io/sealed-secrets
    version: __PIN_SEALED_SECRETS__
    releaseName: sealed-secrets
    namespace: sealed-secrets
    includeCRDs: true
    valuesFile: values.yaml
```
`components/sealed-secrets/values.yaml`:
```yaml
# Fixed name so kubeseal's --controller-name is stable.
fullnameOverride: sealed-secrets-controller
resources:
  requests: {cpu: 10m, memory: 64Mi}
  limits: {cpu: 500m, memory: 128Mi}
```
`cluster/overlays/sealed-secrets/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/sealed-secrets
components:
  - ../../shared/common
```

- [x] **Step 2: Run validation — expect the pin failure**

Run: `infra/gitops/scripts/validate.sh cluster/overlays/sealed-secrets`
Expected: `FAIL [repo] unpinned chart version placeholder(s) left` (and a build failure for the invalid version).

- [x] **Step 3: Pin the chart** (procedure above; repo `sealed-secrets/sealed-secrets`, token `__PIN_SEALED_SECRETS__`). Check `helm show values sealed-secrets/sealed-secrets --version <v> | yq '.fullnameOverride, .resources'` returns keys (not an error).

- [x] **Step 4: Add the Application**

`cluster/apps/sealed-secrets.yaml`:
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: sealed-secrets
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "-2"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    # repoURL/targetRevision are overridden by the root Application
    # (single source: Ansible group_vars gitops_repo_url / gitops_revision).
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/sealed-secrets
  destination:
    server: https://kubernetes.default.svc
    namespace: sealed-secrets
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```
`cluster/apps/kustomization.yaml` → `resources:` becomes (and the shared
component is included so the Applications carry the project label):
```yaml
resources:
  - sealed-secrets.yaml
components:
  - ../shared/common
```

- [x] **Step 5: Run validation — must pass**

Run: `infra/gitops/scripts/validate.sh`
Expected: `ok   cluster/apps`, `ok   cluster/overlays/sealed-secrets`, exit 0.

- [x] **Step 6: Commit**

```bash
git add infra/gitops
git commit -m "infra(gitops): add Sealed Secrets controller (wave -2)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 8: Storage — local-path-provisioner and EFS CSI driver (wave -2)

**Files:**
- Create: `infra/gitops/components/local-path/kustomization.yaml`, `local-path-storage.yaml` (vendored)
- Create: `infra/gitops/components/efs-csi/kustomization.yaml`, `values.yaml`, `storageclass.yaml`
- Create: `infra/gitops/cluster/overlays/local-path/kustomization.yaml`, `cluster/overlays/efs-csi/kustomization.yaml`
- Create: `infra/gitops/cluster/apps/local-path.yaml`, `cluster/apps/efs-csi.yaml`
- Modify: `infra/gitops/cluster/apps/kustomization.yaml`

**Interfaces:**
- Consumes: `cluster/shared/common`.
- Produces: default StorageClass `local-path`; StorageClass `efs` (provisioner `efs.csi.aws.com`, never default) for static PVs with `volumeHandle: fs-0830b546aab35a39b:/kube-project/<subdir>` and `mountOptions: [tls]`.

- [x] **Step 1: Vendor the local-path manifest**

Find the latest release tag on https://github.com/rancher/local-path-provisioner/releases, then:
```bash
cd infra/gitops/components/local-path
curl -fsSL -o local-path-storage.yaml https://raw.githubusercontent.com/rancher/local-path-provisioner/<tag>/deploy/local-path-storage.yaml
sed -i "1i # Vendored from rancher/local-path-provisioner <tag> (deploy/local-path-storage.yaml)." local-path-storage.yaml
```

- [x] **Step 2: Write the local-path base**

`components/local-path/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - local-path-storage.yaml
patches:
  # Default StorageClass: Prometheus/Alertmanager/Loki PVCs land on the node's
  # local disk (Prometheus advises against NFS/EFS).
  - target:
      kind: StorageClass
      name: local-path
    patch: |-
      apiVersion: storage.k8s.io/v1
      kind: StorageClass
      metadata:
        name: local-path
        annotations:
          storageclass.kubernetes.io/is-default-class: "true"
  - target:
      kind: Deployment
      name: local-path-provisioner
    patch: |-
      - op: add
        path: /spec/template/spec/containers/0/resources
        value:
          requests: {cpu: 10m, memory: 32Mi}
          limits: {cpu: 200m, memory: 64Mi}
```
`cluster/overlays/local-path/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/local-path
components:
  - ../../shared/common
```

- [x] **Step 3: Write the EFS base (unpinned)**

`components/efs-csi/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: kube-system
helmCharts:
  - name: aws-efs-csi-driver
    repo: https://kubernetes-sigs.github.io/aws-efs-csi-driver
    version: __PIN_EFS_CSI__
    releaseName: aws-efs-csi-driver
    namespace: kube-system
    valuesFile: values.yaml
resources:
  - storageclass.yaml
```
`components/efs-csi/values.yaml`:
```yaml
# Static provisioning only: the instances' IAM role has no EFS API rights, so
# the controller (dynamic access points) is not deployed. Only the node
# DaemonSet, which mounts the PVs (efs-utils, TLS in transit).
controller:
  create: false
storageClasses: []
node:
  resources:
    requests: {cpu: 20m, memory: 64Mi}
    limits: {cpu: 500m, memory: 128Mi}
sidecars:
  livenessProbe:
    resources:
      requests: {cpu: 10m, memory: 16Mi}
      limits: {cpu: 100m, memory: 32Mi}
  nodeDriverRegistrar:
    resources:
      requests: {cpu: 10m, memory: 16Mi}
      limits: {cpu: 100m, memory: 32Mi}
```
`components/efs-csi/storageclass.yaml`:
```yaml
# Used by static PVs only (storageClassName: efs). Example PV:
#   csi: {driver: efs.csi.aws.com, volumeHandle: "fs-0830b546aab35a39b:/kube-project/<subdir>"}
#   mountOptions: [tls]
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: efs
provisioner: efs.csi.aws.com
reclaimPolicy: Retain
```
`cluster/overlays/efs-csi/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/efs-csi
components:
  - ../../shared/common
```

- [x] **Step 4: Run validation — expect the pin failure**

Run: `infra/gitops/scripts/validate.sh cluster/overlays/local-path cluster/overlays/efs-csi`
Expected: `ok   cluster/overlays/local-path`; `FAIL [repo] unpinned ...` for efs-csi.

- [x] **Step 5: Pin efs-csi** (repo `efs-csi/aws-efs-csi-driver`, token `__PIN_EFS_CSI__`). Check the keys exist: `helm show values efs-csi/aws-efs-csi-driver --version <v> | yq '.controller.create, .node.resources, .sidecars | keys'`. If `controller.create` is absent in that version, use the key the chart documents for disabling the controller Deployment instead, and say so in the commit message. **Done 2026-12-02: pinned 4.6.0 (driver 3.6.0), not 5.0.0 — driver 4.0.0 is a brand-new major (2026-11-30) whose changelog could not be reviewed; revisit later.**

- [x] **Step 6: Add the Applications**

`cluster/apps/local-path.yaml`:
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: local-path
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "-2"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/local-path
  destination:
    server: https://kubernetes.default.svc
    namespace: local-path-storage
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```
`cluster/apps/efs-csi.yaml`:
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: efs-csi
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "-2"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/efs-csi
  destination:
    server: https://kubernetes.default.svc
    namespace: kube-system
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - ServerSideApply=true
```
Add both to `cluster/apps/kustomization.yaml`:
```yaml
resources:
  - sealed-secrets.yaml
  - local-path.yaml
  - efs-csi.yaml
```

- [x] **Step 7: Run validation — must pass**

Run: `infra/gitops/scripts/validate.sh`
Expected: `ok` for `cluster/apps`, `sealed-secrets`, `local-path`, `efs-csi`; exit 0.

- [x] **Step 8: Commit**

```bash
git add infra/gitops
git commit -m "infra(gitops): add local-path (default) and static EFS CSI storage (wave -2)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 9: Traefik on NodePort 80/443 (wave -1)

**Files:**
- Create: `infra/gitops/components/traefik/kustomization.yaml`, `values.yaml`
- Create: `infra/gitops/cluster/overlays/traefik/kustomization.yaml`
- Create: `infra/gitops/cluster/apps/traefik.yaml`
- Modify: `infra/gitops/cluster/apps/kustomization.yaml`

**Interfaces:**
- Consumes: API server `--service-node-port-range=80-32767` (Tasks 3–4, live in Task 17).
- Produces: default IngressClass `traefik`; Service `traefik` type NodePort with nodePorts 80 (`web`) and 443 (`websecure`); global HTTP→HTTPS redirect on `web`.

- [x] **Step 1: Write the base (unpinned)**

`components/traefik/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: traefik
helmCharts:
  - name: traefik
    repo: https://traefik.github.io/charts
    version: __PIN_TRAEFIK__
    releaseName: traefik
    namespace: traefik
    includeCRDs: true
    valuesFile: values.yaml
```
`components/traefik/values.yaml`:
```yaml
deployment:
  replicas: 1
ingressClass:
  enabled: true
  isDefaultClass: true
  name: traefik
providers:
  kubernetesIngress:
    enabled: true
  kubernetesCRD:
    enabled: true
# Entry point = kube-1's public IP. The security group only opens 80/443, so
# the NodePort Service uses exactly those ports (API server range widened to
# 80-32767 by Ansible). kube-proxy forwards to Traefik wherever it runs.
service:
  spec:
    type: NodePort
    externalTrafficPolicy: Cluster
ports:
  web:
    nodePort: 80
    http:
      # Global HTTP -> HTTPS redirect (Let's Encrypt HTTP-01 follows it).
      redirections:
        entryPoint:
          to: websecure
          scheme: https
          permanent: true
  websecure:
    nodePort: 443
    http:
      tls:
        enabled: true
ingressRoute:
  dashboard:
    enabled: false
resources:
  requests: {cpu: 50m, memory: 100Mi}
  limits: {cpu: "1", memory: 200Mi}
```
`cluster/overlays/traefik/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/traefik
components:
  - ../../shared/common
```

- [x] **Step 2: Run validation — expect the pin failure**

Run: `infra/gitops/scripts/validate.sh cluster/overlays/traefik`
Expected: `FAIL [repo] unpinned chart version placeholder(s) left`.

- [x] **Step 3: Pin Traefik** (repo `traefik/traefik`, token `__PIN_TRAEFIK__`). Check where the options live for that version: `helm show values traefik/traefik --version <v> | yq '.ports.web.http, .ports.websecure.http.tls, .service.spec'` — in chart 42.x the Service type is `service.spec.type` (default `LoadBalancer`!), redirections and TLS sit under `ports.<name>.http`. Misplaced keys are silently ignored, so also assert the rendered Service type/nodePorts (Step 4) and the container args (`--entryPoints.web.http.redirections...`, `--entryPoints.websecure.http.tls=true`). **Done 2026-12-02: pinned 42.4.3 (Traefik v3.7.20), not 43.0.0 (new chart major not reviewed); values paths corrected accordingly.**

- [x] **Step 4: Assert the rendered Service**

Run:
```bash
kustomize build --enable-helm infra/gitops/cluster/overlays/traefik | yq 'select(.kind=="Service" and .metadata.name=="traefik") | [.spec.type, (.spec.ports[] | .name + ":" + (.nodePort|tostring))]'
```
Expected: `NodePort`, `web:80`, `websecure:443`.

- [x] **Step 5: Add the Application** (`cluster/apps/traefik.yaml`)

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: traefik
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "-1"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/traefik
  destination:
    server: https://kubernetes.default.svc
    namespace: traefik
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```
Append `- traefik.yaml` to `cluster/apps/kustomization.yaml` resources.

- [x] **Step 6: Run validation — must pass**

Run: `infra/gitops/scripts/validate.sh`
Expected: all `ok`, exit 0.

- [x] **Step 7: Commit**

```bash
git add infra/gitops
git commit -m "infra(gitops): add Traefik ingress controller on NodePort 80/443 (wave -1)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 9b: Retarget Kubernetes 1.36 (offline)

Added 2026-12-02 (spec "Révision du 2026-12-02"): no maintained cert-manager
supports 1.31, the whole stack supports 1.36.

**Files:**
- Modify: `infra/ansible/inventory/group_vars/all.yml` (`kubernetes_minor_version: "1.36"`, `calico_version: "v3.33.1"`)
- Modify: `infra/gitops/scripts/validate.sh` (validate against Kubernetes 1.36 schemas)

**Interfaces:**
- Consumes: Tasks 2–9.
- Produces: Ansible targeting 1.36 / Calico v3.33.1 (applied by the rebuild in Task 17 Step 3c); `validate.sh` checking 1.36 schemas; `kubectl` 1.36 on mother.

- [x] **Step 1: Update `group_vars/all.yml`** — `kubernetes_minor_version: "1.36"`, `calico_version: "v3.33.1"`.

- [x] **Step 2: Update `validate.sh`** — header comment and `-kubernetes-version 1.36.0`.

- [x] **Step 3: Move kubectl to 1.36 on mother (WSL)**
```bash
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.36/deb/Release.key | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.36/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update && sudo apt-get install -y kubectl
kubectl version --client
```
Expected: `Client Version: v1.36.x`.

- [x] **Step 4: Re-run all checks**
```bash
~/kube-project/infra/ansible/tests/check-localhost-become.sh && ~/kube-project/infra/ansible/tests/check-kubeadm-config.sh
~/kube-project/infra/gitops/scripts/validate.sh
```
Expected: both Ansible tests OK; every overlay `ok` against 1.36, exit 0.

- [x] **Step 5: Commit**

---

### Task 10: cert-manager and Let's Encrypt issuers (waves -1 and 0)

**Files:**
- Create: `infra/gitops/components/cert-manager/kustomization.yaml`, `values.yaml`
- Create: `infra/gitops/components/cert-manager-issuers/kustomization.yaml`, `cluster-issuers.yaml`
- Create: `infra/gitops/cluster/overlays/cert-manager/kustomization.yaml`, `cluster/overlays/cert-manager-issuers/kustomization.yaml`
- Create: `infra/gitops/cluster/apps/cert-manager.yaml`, `cluster/apps/cert-manager-issuers.yaml`
- Modify: `infra/gitops/cluster/apps/kustomization.yaml`

**Interfaces:**
- Consumes: IngressClass `traefik` (Task 9).
- Produces: ClusterIssuers `letsencrypt-staging` and `letsencrypt-prod` (HTTP-01 via IngressClass `traefik`, account `theo.deschamps@epitech.eu`) — referenced by name from the issuer patch in `cluster/shared/common`.

- [x] **Step 1: Write the cert-manager base (unpinned)**

`components/cert-manager/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: cert-manager
helmCharts:
  - name: cert-manager
    repo: https://charts.jetstack.io
    version: __PIN_CERT_MANAGER__
    releaseName: cert-manager
    namespace: cert-manager
    valuesFile: values.yaml
```
`components/cert-manager/values.yaml`:
```yaml
crds:
  enabled: true
  keep: true
# Helm post-install hook that only makes sense with `helm install`.
startupapicheck:
  enabled: false
resources:
  requests: {cpu: 20m, memory: 64Mi}
  limits: {cpu: 500m, memory: 128Mi}
webhook:
  resources:
    requests: {cpu: 10m, memory: 32Mi}
    limits: {cpu: 200m, memory: 64Mi}
cainjector:
  resources:
    requests: {cpu: 10m, memory: 32Mi}
    limits: {cpu: 200m, memory: 64Mi}
```

- [x] **Step 2: Write the issuers base**

`components/cert-manager-issuers/cluster-issuers.yaml`:
```yaml
# Staging: untrusted certs, generous rate limits -> use while iterating and for
# cluster rebuild tests. Prod: trusted certs, 5 duplicate certs/week.
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-staging
spec:
  acme:
    server: https://acme-staging-v02.api.letsencrypt.org/directory
    email: theo.deschamps@epitech.eu
    privateKeySecretRef:
      name: letsencrypt-staging-account
    solvers:
      - http01:
          ingress:
            ingressClassName: traefik
---
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: theo.deschamps@epitech.eu
    privateKeySecretRef:
      name: letsencrypt-prod-account
    solvers:
      - http01:
          ingress:
            ingressClassName: traefik
```
`components/cert-manager-issuers/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - cluster-issuers.yaml
```
`cluster/overlays/cert-manager/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/cert-manager
components:
  - ../../shared/common
```
`cluster/overlays/cert-manager-issuers/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/cert-manager-issuers
components:
  - ../../shared/common
```

- [x] **Step 3: Run validation — expect the pin failure, then pin**

Run: `infra/gitops/scripts/validate.sh cluster/overlays/cert-manager cluster/overlays/cert-manager-issuers`
Expected: `FAIL [repo] unpinned ...`. Pin (repo `jetstack/cert-manager`, token `__PIN_CERT_MANAGER__`); check `helm show values jetstack/cert-manager --version <v> | yq '.crds, .startupapicheck.enabled'`. **Done 2026-12-02: pinned v1.21.3 (supports Kubernetes 1.33–1.36). This check revealed that no maintained cert-manager supports 1.31 → Task 9b. Note: cert-manager chart versions start with `v`.**

- [x] **Step 4: Add the Applications**

`cluster/apps/cert-manager.yaml`:
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: cert-manager
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "-1"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/cert-manager
  destination:
    server: https://kubernetes.default.svc
    namespace: cert-manager
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```
`cluster/apps/cert-manager-issuers.yaml`:
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: cert-manager-issuers
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "0"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/cert-manager-issuers
  destination:
    server: https://kubernetes.default.svc
    namespace: cert-manager
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - ServerSideApply=true
```
Append `- cert-manager.yaml` and `- cert-manager-issuers.yaml` to `cluster/apps/kustomization.yaml`.

- [x] **Step 5: Run validation — must pass**

Run: `infra/gitops/scripts/validate.sh`
Expected: all `ok`, exit 0.

- [x] **Step 6: Commit**

```bash
git add infra/gitops
git commit -m "infra(gitops): add cert-manager and Let's Encrypt staging/prod issuers (waves -1/0)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 11: ArgoCD component (wave 0, self-managed)

**Files:**
- Create: `infra/gitops/components/argocd/kustomization.yaml`, `values.yaml`
- Create: `infra/gitops/cluster/overlays/argocd/kustomization.yaml`
- Create: `infra/gitops/cluster/apps/argocd.yaml`
- Modify: `infra/gitops/cluster/apps/kustomization.yaml`

**Interfaces:**
- Consumes: Traefik, cert-manager, `cluster/shared/common`.
- Produces: `components/argocd/kustomization.yaml` whose `helmCharts[0]` (`name`, `repo`, `version`, `releaseName: argocd`, `namespace: argocd`) and `values.yaml` are **read by Ansible** (Task 12) for the bootstrap `helm install` — keep them the single definition. Ingress host `argocd.cluster-domain`; ConfigMap `argocd-cm` `url`.

- [x] **Step 1: Write the base (unpinned)**

`components/argocd/kustomization.yaml`:
```yaml
# Also read by Ansible (role gitops-bootstrap): same chart, version, release
# name and values for the bootstrap `helm install` and for self-management.
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: argocd
helmCharts:
  - name: argo-cd
    repo: https://argoproj.github.io/argo-helm
    version: __PIN_ARGOCD__
    releaseName: argocd
    namespace: argocd
    includeCRDs: true
    valuesFile: values.yaml
```
`components/argocd/values.yaml`:
```yaml
global:
  domain: argocd.cluster-domain
configs:
  params:
    # TLS is terminated by Traefik; ArgoCD serves plain HTTP behind it.
    server.insecure: true
  cm:
    # Our components are kustomize bases that inflate Helm charts.
    kustomize.buildOptions: --enable-helm
    application.resourceTrackingMethod: annotation
    # Restore health assessment of Application resources (removed in ArgoCD
    # 1.8) so app-of-apps sync waves wait for each wave to be Healthy.
    resource.customizations.health.argoproj.io_Application: |
      hs = {}
      hs.status = "Progressing"
      hs.message = ""
      if obj.status ~= nil and obj.status.health ~= nil then
        hs.status = obj.status.health.status
        if obj.status.health.message ~= nil then
          hs.message = obj.status.health.message
        end
      end
      return hs
# Not used (YAGNI): no ApplicationSets, no notifications; dex decided in
# sub-project 3.
dex:
  enabled: false
notifications:
  enabled: false
applicationSet:
  replicas: 0
  resources:
    requests: {cpu: 10m, memory: 32Mi}
    limits: {cpu: 200m, memory: 64Mi}
controller:
  resources:
    requests: {cpu: 100m, memory: 256Mi}
    limits: {cpu: "1", memory: 512Mi}
repoServer:
  resources:
    requests: {cpu: 50m, memory: 256Mi}
    limits: {cpu: "1", memory: 512Mi}
server:
  resources:
    requests: {cpu: 50m, memory: 128Mi}
    limits: {cpu: "1", memory: 256Mi}
  ingress:
    enabled: true
    ingressClassName: traefik
    tls: true
redis:
  resources:
    requests: {cpu: 20m, memory: 64Mi}
    limits: {cpu: 200m, memory: 128Mi}
redisSecretInit:
  resources:
    requests: {cpu: 10m, memory: 32Mi}
    limits: {cpu: 200m, memory: 64Mi}
```
`cluster/overlays/argocd/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/argocd
components:
  - ../../shared/common
replacements:
  # ArgoCD's public URL (needed for OIDC redirects in sub-project 3).
  - source:
      kind: ConfigMap
      name: cluster-settings
      fieldPath: data.domain
    targets:
      - select:
          kind: ConfigMap
          name: argocd-cm
        fieldPaths:
          - data.url
        options:
          delimiter: "."
          index: 1
```

- [x] **Step 2: Run validation — expect the pin failure, then pin**

Run: `infra/gitops/scripts/validate.sh cluster/overlays/argocd` → `FAIL [repo] unpinned ...`.
Pin (repo `argo/argo-cd`, token `__PIN_ARGOCD__`). The ArgoCD version behind the chart (`appVersion`) must support Kubernetes 1.36 — check the "Tested versions" table in that ArgoCD release's docs (`https://argo-cd.readthedocs.io/en/<appVersion>/operator-manual/installation/#tested-versions`); if 1.36 is not listed, step down to the newest chart whose `appVersion` lists it. Check keys: `helm show values argo/argo-cd --version <v> | yq '.dex.enabled, .notifications.enabled, .applicationSet.replicas, .redisSecretInit, .server.ingress.tls'`. **Done 2026-12-02: pinned 10.20.4 (Argo CD v3.6.4, tested on Kubernetes 1.34–1.37); all values keys checked.**

- [x] **Step 3: Assert host and URL substitution**

Run:
```bash
kustomize build --enable-helm infra/gitops/cluster/overlays/argocd | yq 'select(.kind=="Ingress") | .spec.rules[0].host, select(.kind=="ConfigMap" and .metadata.name=="argocd-cm") | .data.url'
```
Expected: `argocd.35-181-88-225.sslip.io` and `https://argocd.35-181-88-225.sslip.io`.

- [x] **Step 4: Add the Application** (`cluster/apps/argocd.yaml`)

No finalizer and `prune: false`: deleting/pruning this Application must never delete ArgoCD itself.
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: argocd
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "0"
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/argocd
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: false
      selfHeal: true
    syncOptions:
      - ServerSideApply=true
```
Append `- argocd.yaml` to `cluster/apps/kustomization.yaml`.

- [x] **Step 5: Run validation — must pass**

Run: `infra/gitops/scripts/validate.sh`
Expected: all `ok`, exit 0.

- [x] **Step 6: Commit**

```bash
git add infra/gitops
git commit -m "infra(gitops): add self-managed ArgoCD component (wave 0)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 12: Ansible GitOps bootstrap role

**Files:**
- Create: `infra/ansible/roles/gitops-bootstrap/defaults/main.yml`
- Create: `infra/ansible/roles/gitops-bootstrap/tasks/main.yml`
- Create: `infra/ansible/roles/gitops-bootstrap/templates/root-app.yaml.j2`
- Modify: `infra/ansible/inventory/group_vars/all.yml` (+ `gitops_repo_url`, `gitops_revision`)
- Modify: `infra/ansible/requirements.yml` (+ `kubernetes.core`)
- Modify: `infra/ansible/playbooks/site.yml`

**Interfaces:**
- Consumes: `infra/gitops/components/argocd/{kustomization,values}.yaml` (Task 11); `cluster/apps/` (Tasks 6–11, 13–15); the Sealed Secrets controller name/namespace/label (Task 7).
- Produces: ArgoCD release `argocd` in namespace `argocd`; Application `root` (path `infra/gitops/cluster/apps`); file `infra/ansible/secrets/sealed-secrets-key.yaml` on the control machine (restored on every later run before the controller starts).

- [x] **Step 1: Add the Git source to `inventory/group_vars/all.yml`** (append)

```yaml

# GitOps source followed by ArgoCD (single place: injected into every child
# Application by the root Application). Switch to the school repo here.
gitops_repo_url: "https://github.com/TheoDeschamps/kube-project.git"
gitops_revision: "main"
```

- [x] **Step 2: Add `kubernetes.core` to `requirements.yml`**

```yaml
collections:
  - name: community.general
  - name: ansible.posix
  - name: kubernetes.core
```

- [x] **Step 3: Create `roles/gitops-bootstrap/defaults/main.yml`**

```yaml
---
helm_version: "v3.22.1"   # pinned 2026-12-02 (latest v3, arm64 tarball verified)
gitops_dir: "{{ playbook_dir }}/../../gitops"
kubeconfig_path: /etc/kubernetes/admin.conf
sealed_secrets_namespace: sealed-secrets
sealed_secrets_key_file: "{{ playbook_dir }}/../secrets/sealed-secrets-key.yaml"
```
Pin Helm 3 for kube-1 (arm64 build): latest stable v3 tag from
```bash
curl -s 'https://api.github.com/repos/helm/helm/releases?per_page=30' | yq -p json '.[].tag_name' | grep -E '^v3\.[0-9]+\.[0-9]+$' | head -1
```
then `sed -i 's/__PIN_HELM__/"<tag>"/' infra/ansible/roles/gitops-bootstrap/defaults/main.yml`.

- [x] **Step 4: Create `roles/gitops-bootstrap/templates/root-app.yaml.j2`**

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd
spec:
  project: default
  source:
    repoURL: "{{ gitops_repo_url }}"
    targetRevision: "{{ gitops_revision }}"
    path: infra/gitops/cluster/apps
    kustomize:
      patches:
        # Child Applications follow the same repo/branch as this one, so the
        # Git source is defined once (Ansible group_vars).
        - target:
            kind: Application
          patch: |-
            - op: replace
              path: /spec/source/repoURL
              value: "{{ gitops_repo_url }}"
            - op: replace
              path: /spec/source/targetRevision
              value: "{{ gitops_revision }}"
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

- [x] **Step 5: Create `roles/gitops-bootstrap/tasks/main.yml`**

```yaml
---
# The only imperative GitOps step: restore the Sealed Secrets key, install
# ArgoCD with the exact chart/values it will later manage itself, and hand over
# to the root Application. Everything else comes from Git (infra/gitops).

- name: Install pip for the Kubernetes Python client
  ansible.builtin.dnf:
    name: python3-pip
    state: present

- name: Install the Kubernetes Python client used by kubernetes.core
  ansible.builtin.pip:
    name: kubernetes
    state: present

- name: Install Helm
  ansible.builtin.unarchive:
    src: "https://get.helm.sh/helm-{{ helm_version }}-linux-arm64.tar.gz"
    dest: /usr/local/bin
    remote_src: true
    extra_opts:
      - --strip-components=1
      - linux-arm64/helm
    creates: /usr/local/bin/helm

- name: Check for a saved Sealed Secrets key on the control machine
  ansible.builtin.stat:
    path: "{{ sealed_secrets_key_file }}"
  register: saved_sealing_key
  delegate_to: localhost
  become: false

- name: Create the Sealed Secrets namespace
  kubernetes.core.k8s:
    kubeconfig: "{{ kubeconfig_path }}"
    kind: Namespace
    name: "{{ sealed_secrets_namespace }}"
    state: present

- name: Restore the saved key before the controller starts (keeps SealedSecrets in Git decryptable)
  kubernetes.core.k8s:
    kubeconfig: "{{ kubeconfig_path }}"
    namespace: "{{ sealed_secrets_namespace }}"
    definition: "{{ lookup('ansible.builtin.file', sealed_secrets_key_file) | from_yaml_all | select | list }}"
    state: present
  when: saved_sealing_key.stat.exists

- name: Read the ArgoCD chart definition shared with kustomize
  ansible.builtin.set_fact:
    argocd_chart: "{{ (lookup('ansible.builtin.file', gitops_dir ~ '/components/argocd/kustomization.yaml') | from_yaml).helmCharts[0] }}"

- name: Copy the ArgoCD values shared with kustomize
  ansible.builtin.copy:
    src: "{{ gitops_dir }}/components/argocd/values.yaml"
    dest: /etc/kubernetes/argocd-values.yaml
    mode: "0600"

- name: Install ArgoCD (it takes over its own release once the root app syncs)
  kubernetes.core.helm:
    kubeconfig: "{{ kubeconfig_path }}"
    binary_path: /usr/local/bin/helm
    name: "{{ argocd_chart.releaseName }}"
    chart_ref: "{{ argocd_chart.name }}"
    chart_repo_url: "{{ argocd_chart.repo }}"
    chart_version: "{{ argocd_chart.version }}"
    release_namespace: "{{ argocd_chart.namespace }}"
    create_namespace: true
    values_files:
      - /etc/kubernetes/argocd-values.yaml
    wait: true
    state: present

- name: Apply the root Application
  kubernetes.core.k8s:
    kubeconfig: "{{ kubeconfig_path }}"
    definition: "{{ lookup('ansible.builtin.template', 'root-app.yaml.j2') | from_yaml }}"
    state: present

- name: Wait for the Sealed Secrets controller key (deployed by ArgoCD, wave -2)
  kubernetes.core.k8s_info:
    kubeconfig: "{{ kubeconfig_path }}"
    kind: Secret
    namespace: "{{ sealed_secrets_namespace }}"
    label_selectors:
      - sealedsecrets.bitnami.com/sealed-secrets-key
  register: sealing_keys
  until: sealing_keys.resources | length > 0
  retries: 60
  delay: 10
  when: not saved_sealing_key.stat.exists

- name: Save the key on the control machine (gitignored secrets/, back it up)
  ansible.builtin.copy:
    content: |
      {% for s in sealing_keys.resources %}
      ---
      {{ {'apiVersion': 'v1', 'kind': 'Secret', 'type': s.type,
          'metadata': {'name': s.metadata.name, 'namespace': s.metadata.namespace, 'labels': s.metadata.labels},
          'data': s.data} | to_nice_yaml }}
      {% endfor %}
    dest: "{{ sealed_secrets_key_file }}"
    mode: "0600"
  delegate_to: localhost
  become: false
  when: not saved_sealing_key.stat.exists
```

- [x] **Step 6: Add the bootstrap play to `playbooks/site.yml`** (append)

```yaml

- name: Bootstrap GitOps (ArgoCD + root Application)
  hosts: control_plane
  become: true
  roles:
    - gitops-bootstrap
```

- [x] **Step 7: Verify (offline)**

Run (from `infra/ansible`):
```bash
ansible-galaxy collection install -r requirements.yml
ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml --syntax-check
tests/check-localhost-become.sh
grep -n '__PIN_' roles/gitops-bootstrap/defaults/main.yml || echo "helm pinned"
ansible -i localhost, localhost -c local -m ansible.builtin.debug -a "msg={{ (lookup('ansible.builtin.file', '../gitops/components/argocd/kustomization.yaml') | from_yaml).helmCharts[0].version }}"
ansible -i localhost, localhost -c local -m ansible.builtin.template -a "src=roles/gitops-bootstrap/templates/root-app.yaml.j2 dest=/tmp/root-app.yaml" -e @inventory/group_vars/all.yml >/dev/null && yq '.spec.source.kustomize.patches[0].patch' /tmp/root-app.yaml
```
Expected: syntax OK; `OK: all localhost-delegated tasks set become: false`; `helm pinned`; the debug prints the pinned ArgoCD chart version; the patch shows the GitHub URL and `main`.

- [x] **Step 8: Commit**

```bash
git add infra/ansible
git commit -m "infra(ansible): add gitops-bootstrap role (Sealed Secrets key, ArgoCD, root app)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 13: Headlamp dashboard (wave 1)

**Files:**
- Create: `infra/gitops/components/headlamp/kustomization.yaml`, `values.yaml`, `admin-serviceaccount.yaml`
- Create: `infra/gitops/cluster/overlays/headlamp/kustomization.yaml`
- Create: `infra/gitops/cluster/apps/headlamp.yaml`
- Modify: `infra/gitops/cluster/apps/kustomization.yaml`

**Interfaces:**
- Consumes: Traefik, issuers, `cluster/shared/common`.
- Produces: Ingress `headlamp.cluster-domain`; ServiceAccount `headlamp/headlamp-admin` bound to `cluster-admin` (temporary, removed in sub-project 3) for `kubectl create token headlamp-admin -n headlamp --duration=8h`.

- [x] **Step 1: Write the base (unpinned)**

`components/headlamp/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: headlamp
helmCharts:
  - name: headlamp
    repo: https://kubernetes-sigs.github.io/headlamp/
    version: __PIN_HEADLAMP__
    releaseName: headlamp
    namespace: headlamp
    valuesFile: values.yaml
resources:
  - admin-serviceaccount.yaml
```
`components/headlamp/values.yaml`:
```yaml
# Least privilege: the chart binds Headlamp's own pod ServiceAccount to
# cluster-admin by default. Disable it: what a user can do comes from the
# token they log in with (temporary SA token now, OIDC in sub-project 3).
clusterRoleBinding:
  create: false
replicaCount: 1
resources:
  requests: {cpu: 10m, memory: 64Mi}
  limits: {cpu: 500m, memory: 128Mi}
ingress:
  enabled: true
  ingressClassName: traefik
  hosts:
    - host: headlamp.cluster-domain
      paths:
        - path: /
          type: Prefix
  tls:
    - secretName: headlamp-tls
      hosts:
        - headlamp.cluster-domain
```
`components/headlamp/admin-serviceaccount.yaml`:
```yaml
# TEMPORARY (until OIDC, sub-project 3): log in to Headlamp with a short-lived
# token, never stored: kubectl create token headlamp-admin -n headlamp --duration=8h
apiVersion: v1
kind: ServiceAccount
metadata:
  name: headlamp-admin
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: headlamp-admin
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: headlamp-admin
    namespace: headlamp
```
`cluster/overlays/headlamp/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/headlamp
components:
  - ../../shared/common
```

- [x] **Step 2: Validate (pin failure), pin, check keys**

Run: `infra/gitops/scripts/validate.sh cluster/overlays/headlamp` → `FAIL [repo] unpinned ...`.
Pin (repo `headlamp/headlamp`, token `__PIN_HEADLAMP__`); check `helm show values headlamp/headlamp --version <v> | yq '.ingress'` matches the `hosts[].paths[].{path,type}` / `tls` shape used above (adapt `type` to the chart's expected key if it differs).

**Done 2026-12-02: pinned 0.46.0. The chart binds its own pod ServiceAccount to cluster-admin by default (`clusterRoleBinding.create: true`, also clashing by name with `headlamp-admin`) → disabled above (least privilege).**

- [x] **Step 3: Add the Application** (`cluster/apps/headlamp.yaml`)

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: headlamp
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "1"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/headlamp
  destination:
    server: https://kubernetes.default.svc
    namespace: headlamp
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```
Append `- headlamp.yaml` to `cluster/apps/kustomization.yaml`.

- [x] **Step 4: Run validation — must pass; assert the host**

Run: `infra/gitops/scripts/validate.sh && kustomize build --enable-helm infra/gitops/cluster/overlays/headlamp | yq 'select(.kind=="Ingress") | .spec.rules[0].host, .metadata.annotations."cert-manager.io/cluster-issuer"'`
Expected: all `ok`; `headlamp.35-181-88-225.sslip.io`, `letsencrypt-staging`.

- [x] **Step 5: Commit**

```bash
git add infra/gitops
git commit -m "infra(gitops): add Headlamp dashboard with temporary token login (wave 1)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 14: kube-prometheus-stack with Discord alerting (wave 2)

**Files:**
- Create: `infra/gitops/components/kube-prometheus-stack/kustomization.yaml`, `values.yaml`
- Create: `infra/gitops/cluster/overlays/kube-prometheus-stack/kustomization.yaml`
- Create: `infra/gitops/cluster/apps/kube-prometheus-stack.yaml`
- Modify: `infra/gitops/cluster/apps/kustomization.yaml`

**Interfaces:**
- Consumes: control-plane metrics endpoints (Tasks 3–4), default StorageClass `local-path`, cert-manager (operator webhook certs), Loki Service `loki.logging.svc.cluster.local:3100` (Task 15).
- Produces: Grafana Ingress `grafana.cluster-domain`; Secrets expected in namespace `monitoring` (sealed in Task 17): `grafana-admin` (keys `admin-user`, `admin-password`) and `alertmanager-discord` (key `webhook-url`); Prometheus selects every ServiceMonitor/PodMonitor/PrometheusRule in the cluster (no release label needed — used by the app in sub-project 4).

- [x] **Step 1: Write the base (unpinned)**

`components/kube-prometheus-stack/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: monitoring
helmCharts:
  - name: kube-prometheus-stack
    repo: https://prometheus-community.github.io/helm-charts
    version: __PIN_KPS__
    releaseName: kps
    namespace: monitoring
    includeCRDs: true
    valuesFile: values.yaml
```
`components/kube-prometheus-stack/values.yaml`:
```yaml
# --- Control plane targets (exposed by the kubeadm config, see Ansible) ---
kubeEtcd:
  service:
    port: 2381
    targetPort: 2381
# Controller-manager and scheduler serve metrics over https with kubeadm's
# self-signed certs; the chart's default serviceMonitor.tlsConfig already sets
# insecureSkipVerify: true (checked on chart 94.4.0).
kubeControllerManager:
  service:
    port: 10257
    targetPort: 10257
  serviceMonitor:
    https: true
kubeScheduler:
  service:
    port: 10259
    targetPort: 10259
  serviceMonitor:
    https: true
kubeProxy:
  service:
    port: 10249
    targetPort: 10249

prometheusOperator:
  # Webhook certs from cert-manager instead of Helm hook Jobs.
  admissionWebhooks:
    certManager:
      enabled: true
  resources:
    requests: {cpu: 20m, memory: 64Mi}
    limits: {cpu: 500m, memory: 128Mi}
  prometheusConfigReloader:
    resources:
      requests: {cpu: 10m, memory: 32Mi}
      limits: {cpu: 100m, memory: 64Mi}

prometheus:
  prometheusSpec:
    replicas: 1
    retention: 3d
    retentionSize: 4GB
    scrapeInterval: 60s
    evaluationInterval: 60s
    # Pick up ServiceMonitors/rules from any namespace (e.g. the app's repo).
    serviceMonitorSelectorNilUsesHelmValues: false
    podMonitorSelectorNilUsesHelmValues: false
    ruleSelectorNilUsesHelmValues: false
    resources:
      requests: {cpu: 100m, memory: 512Mi}
      limits: {cpu: 1500m, memory: 1Gi}
    storageSpec:
      volumeClaimTemplate:
        spec:
          accessModes: [ReadWriteOnce]
          resources:
            requests:
              storage: 5Gi

alertmanager:
  alertmanagerSpec:
    replicas: 1
    secrets:
      - alertmanager-discord   # mounted at /etc/alertmanager/secrets/alertmanager-discord/
    resources:
      requests: {cpu: 10m, memory: 64Mi}
      limits: {cpu: 200m, memory: 128Mi}
    storage:
      volumeClaimTemplate:
        spec:
          accessModes: [ReadWriteOnce]
          resources:
            requests:
              storage: 1Gi
  config:
    route:
      receiver: discord
      group_by: [alertname, namespace]
      routes:
        - receiver: "null"
          matchers:
            - alertname = "Watchdog"
        - receiver: "null"
          matchers:
            - severity = "info"
    receivers:
      - name: "null"
      - name: discord
        discord_configs:
          - webhook_url_file: /etc/alertmanager/secrets/alertmanager-discord/webhook-url

grafana:
  replicas: 1
  # Stateless: datasources and dashboards come from Git (values + ConfigMaps).
  persistence:
    enabled: false
  # Helm test pod: meaningless under ArgoCD.
  testFramework:
    enabled: false
  admin:
    existingSecret: grafana-admin
    userKey: admin-user
    passwordKey: admin-password
  additionalDataSources:
    - name: Loki
      type: loki
      access: proxy
      url: http://loki.logging.svc.cluster.local:3100
  ingress:
    enabled: true
    ingressClassName: traefik
    hosts:
      - grafana.cluster-domain
    tls:
      - secretName: grafana-tls
        hosts:
          - grafana.cluster-domain
  resources:
    requests: {cpu: 50m, memory: 128Mi}
    limits: {cpu: "1", memory: 256Mi}
  sidecar:
    resources:
      requests: {cpu: 10m, memory: 32Mi}
      limits: {cpu: 200m, memory: 64Mi}

kube-state-metrics:
  resources:
    requests: {cpu: 10m, memory: 64Mi}
    limits: {cpu: 200m, memory: 128Mi}

prometheus-node-exporter:
  resources:
    requests: {cpu: 10m, memory: 32Mi}
    limits: {cpu: 200m, memory: 64Mi}
```
`cluster/overlays/kube-prometheus-stack/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/kube-prometheus-stack
  # sealed/grafana-admin.yaml and sealed/alertmanager-discord.yaml are added
  # in Task 17 (they need the live controller's public key).
components:
  - ../../shared/common
```

- [x] **Step 2: Validate (pin failure), pin, check keys**

Run: `infra/gitops/scripts/validate.sh cluster/overlays/kube-prometheus-stack` → `FAIL [repo] unpinned ...`.
Pin (repo `prometheus-community/kube-prometheus-stack`, token `__PIN_KPS__`). Check:
```bash
helm show values prometheus-community/kube-prometheus-stack --version <v> | yq '.prometheusOperator.admissionWebhooks.certManager, .kubeControllerManager.serviceMonitor.https, .grafana.sidecar.resources'
helm show chart prometheus-community/kube-prometheus-stack --version <v> | yq '.dependencies[] | select(.name=="alertmanager" or .name=="grafana") | .name + " " + .version'
```
`discord_configs.webhook_url_file` needs Alertmanager ≥ 0.26: check `helm show values ... | yq '.alertmanager.alertmanagerSpec.image.tag'` (empty = chart appVersion default; confirm with `helm template` output image tag).

**Done 2026-12-02: pinned 94.4.0 (Prometheus Operator v0.95.2). Findings: `serviceMonitor.insecureSkipVerify` does not exist in the chart (dead key removed; the default `tlsConfig` already skips verification); the Grafana subchart (14.7.0) now comes from `oci://ghcr.io/grafana-community/helm-charts`, so check its options in the embedded subchart (`helm pull ... --untar`, then `charts/grafana/values.yaml`); `grafana.testFramework.enabled: false` added (Helm test pod).**

- [x] **Step 3: Add the Application** (`cluster/apps/kube-prometheus-stack.yaml`)

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: kube-prometheus-stack
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "2"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/kube-prometheus-stack
  destination:
    server: https://kubernetes.default.svc
    namespace: monitoring
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      # kube-prometheus-stack CRDs exceed the client-side apply annotation limit.
      - ServerSideApply=true
```
Append `- kube-prometheus-stack.yaml` to `cluster/apps/kustomization.yaml`.

- [x] **Step 4: Run validation — must pass; assert key settings**

Run:
```bash
infra/gitops/scripts/validate.sh
kustomize build --enable-helm infra/gitops/cluster/overlays/kube-prometheus-stack | yq 'select(.kind=="Prometheus") | .spec.retention + " " + .spec.scrapeInterval'
```
Expected: all `ok`; `3d 60s`.

- [x] **Step 5: Commit**

```bash
git add infra/gitops
git commit -m "infra(gitops): add kube-prometheus-stack with Discord alerting and stateless Grafana (wave 2)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 15: Loki and Grafana Alloy (wave 3)

**Files:**
- Create: `infra/gitops/components/loki/kustomization.yaml`, `values.yaml`
- Create: `infra/gitops/components/alloy/kustomization.yaml`, `values.yaml`
- Create: `infra/gitops/cluster/overlays/loki/kustomization.yaml`, `cluster/overlays/alloy/kustomization.yaml`
- Create: `infra/gitops/cluster/apps/loki.yaml`, `cluster/apps/alloy.yaml`
- Modify: `infra/gitops/cluster/apps/kustomization.yaml`

**Interfaces:**
- Consumes: default StorageClass `local-path`.
- Produces: Service `loki` in namespace `logging`, port 3100 (Grafana datasource from Task 14, Alloy push target); Alloy DaemonSet shipping `/var/log/pods` with labels `namespace`, `pod`, `container`, `app`.

- [x] **Step 1: Write the Loki base (unpinned)**

`components/loki/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: logging
helmCharts:
  - name: loki
    repo: https://grafana.github.io/helm-charts
    version: __PIN_LOKI__
    releaseName: loki
    namespace: logging
    valuesFile: values.yaml
```
`components/loki/values.yaml`:
```yaml
deploymentMode: SingleBinary
loki:
  auth_enabled: false
  commonConfig:
    replication_factor: 1
  storage:
    type: filesystem
  schemaConfig:
    configs:
      - from: "2024-04-01"
        store: tsdb
        object_store: filesystem
        schema: v13
        index:
          prefix: index_
          period: 24h
  limits_config:
    retention_period: 72h
  compactor:
    retention_enabled: true
    delete_request_store: filesystem
singleBinary:
  replicas: 1
  persistence:
    enabled: true
    size: 5Gi
  resources:
    requests: {cpu: 100m, memory: 256Mi}
    limits: {cpu: "1", memory: 512Mi}
# Simple scalable / microservice targets unused in SingleBinary mode.
backend:
  replicas: 0
read:
  replicas: 0
write:
  replicas: 0
# The chart's defaults request several GB of RAM for memcached caches.
chunksCache:
  enabled: false
resultsCache:
  enabled: false
minio:
  enabled: false
gateway:
  enabled: false
lokiCanary:
  enabled: false
test:
  enabled: false
sidecar:
  rules:
    enabled: false
```
`cluster/overlays/loki/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/loki
components:
  - ../../shared/common
```

- [x] **Step 2: Write the Alloy base (unpinned)**

`components/alloy/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: logging
helmCharts:
  - name: alloy
    repo: https://grafana.github.io/helm-charts
    version: __PIN_ALLOY__
    releaseName: alloy
    namespace: logging
    valuesFile: values.yaml
```
`components/alloy/values.yaml`:
```yaml
controller:
  type: daemonset
configReloader:
  resources:
    requests: {cpu: 10m, memory: 16Mi}
    limits: {cpu: 100m, memory: 32Mi}
alloy:
  mounts:
    varlog: true   # /var/log/pods from the node
  # The chart already sets HOSTNAME = spec.nodeName, used by the pipeline below
  # to discover only the pods scheduled on this node.
  resources:
    requests: {cpu: 20m, memory: 96Mi}
    limits: {cpu: 500m, memory: 192Mi}
  configMap:
    create: true
    content: |
      discovery.kubernetes "pods" {
        role = "pod"
        selectors {
          role  = "pod"
          field = "spec.nodeName=" + sys.env("HOSTNAME")
        }
      }

      discovery.relabel "pod_logs" {
        targets = discovery.kubernetes.pods.targets
        rule {
          source_labels = ["__meta_kubernetes_namespace"]
          target_label  = "namespace"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_name"]
          target_label  = "pod"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_container_name"]
          target_label  = "container"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_label_app_kubernetes_io_name"]
          target_label  = "app"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_uid", "__meta_kubernetes_pod_container_name"]
          separator     = "/"
          target_label  = "__path__"
          replacement   = "/var/log/pods/*$1/*.log"
        }
      }

      local.file_match "pod_logs" {
        path_targets = discovery.relabel.pod_logs.output
      }

      loki.source.file "pod_logs" {
        targets    = local.file_match.pod_logs.targets
        forward_to = [loki.process.pod_logs.receiver]
      }

      loki.process "pod_logs" {
        stage.cri {}
        forward_to = [loki.write.default.receiver]
      }

      loki.write "default" {
        endpoint {
          url = "http://loki.logging.svc.cluster.local:3100/loki/api/v1/push"
        }
      }
```
`cluster/overlays/alloy/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../components/alloy
components:
  - ../../shared/common
```

- [x] **Step 3: Validate (pin failures), pin, check keys**

Run: `infra/gitops/scripts/validate.sh cluster/overlays/loki cluster/overlays/alloy` → `FAIL [repo] unpinned ...`.
Pin `grafana/loki` (`__PIN_LOKI__`) and `grafana/alloy` (`__PIN_ALLOY__`). Check:
```bash
helm show values grafana/loki --version <v> | yq '.deploymentMode, .chunksCache.enabled, .resultsCache.enabled, .sidecar.rules.enabled, .lokiCanary.enabled'
helm show values grafana/alloy --version <v> | yq '.controller.type, .alloy.mounts.varlog, .alloy.configMap'
```

**Done 2026-12-02: pinned Loki 7.7.0 (Loki 3.6.20) and Alloy 1.16.0 (Alloy v1.22.0); all values keys checked. The Alloy chart already sets `HOSTNAME` (and `K8S_NODE_NAME`) from `spec.nodeName`, so the planned `extraEnv` was a duplicate and was removed. Rendered Loki has a single `StatefulSet/loki` (no memcached/gateway/minio/canary).**

- [x] **Step 4: Assert the rendered Loki footprint**

Run:
```bash
kustomize build --enable-helm infra/gitops/cluster/overlays/loki | yq 'select(.kind=="StatefulSet" or .kind=="Deployment") | .kind + "/" + .metadata.name'
```
Expected: only `StatefulSet/loki` (no memcached `chunks-cache`/`results-cache`, no `gateway`, no `minio`).

- [x] **Step 5: Add the Applications**

`cluster/apps/loki.yaml`:
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: loki
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "3"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/loki
  destination:
    server: https://kubernetes.default.svc
    namespace: logging
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```
`cluster/apps/alloy.yaml`:
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: alloy
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "3"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/TheoDeschamps/kube-project.git
    targetRevision: main
    path: infra/gitops/cluster/overlays/alloy
  destination:
    server: https://kubernetes.default.svc
    namespace: logging
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```
Append `- loki.yaml` and `- alloy.yaml` to `cluster/apps/kustomization.yaml`.

- [x] **Step 6: Run validation — must pass**

Run: `infra/gitops/scripts/validate.sh`
Expected: `ok` for `cluster/apps` and all 11 overlays, exit 0.

- [x] **Step 7: Commit**

```bash
git add infra/gitops
git commit -m "infra(gitops): add Loki (single binary) and Grafana Alloy log collection (wave 3)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 16: Documentation updates

Per the user's rule, **each file below is proposed (role + exact text) and
written only after explicit approval, one at a time.**

**Files:**
- Modify: `docs/superpowers/PROJECT-NOTES.md`
- Modify: `infra/ansible/DISCOVERY.md`
- Modify: `infra/ansible/README.md`
- Modify: `docs/superpowers/plans/2026-09-21-infra-bootstrap-plan.md`

**Interfaces:**
- Consumes: everything above.
- Produces: up-to-date docs (mandatory deliverable per the subject: provisioning, setup steps, commands).

- [x] **Step 1: `PROJECT-NOTES.md`** — append under "Instructor guidance log":

```markdown
### 2026-10-02 — Operate from the main PC through Tailscale

The instructor wants changes pushed to AWS **from the operator's main PC**
("mother", a desktop — not a laptop) through Tailscale: Ansible, kubectl, helm
and git all run there, kube-1 reached at its Tailscale IP, kube-2/kube-3 via
ProxyJump. Tailscale is not just convenience: the school-managed security
group only opens 80/443 and cannot be changed, so Tailscale is the **only**
path for SSH, the API server (6443) and Ansible.

**Status: designed in sub-project 2 (phase 0)** —
`inventory/hosts-tailscale.ini`, `kube1_private_ip` decoupled from
`ansible_host`, API server cert SAN for the Tailscale IP,
`fetched/kubeconfig-tailscale`. `inventory/hosts.ini` (run on kube-1 over SSM)
stays as the fallback.
```
and in the 2026-09-24 "Ansible should support laptop execution" entry, replace "laptop" with "PC fixe (mother)" and change "Status: documented, not yet implemented." to "Status: implemented by sub-project 2 phase 0 (see the 2026-10-02 entry)."

- [x] **Step 2: `DISCOVERY.md`** — append:

```markdown
## Node capacity (measured 2026-10-02)

| | kube-1 (control plane) | kube-2 / kube-3 |
|---|---|---|
| CPU | 2 × Neoverse-N1 (Graviton2), aarch64 | same |
| RAM seen by the OS | 3.7 GiB | 3.7 GiB |
| RAM used (bare cluster) | 878 Mi | 401 Mi |
| RAM available | 2.7 GiB | 3.2 GiB |
| Root disk | 30 GB (26 GB free) | 30 GB (27 GB free) |
| containerd images | 1.4 GB | 847 MB |

- CPU credit mode (standard/unlimited): unknown (`ec2:DescribeInstanceCreditSpecifications` not tested/allowed).

## Shared EFS

- File system: `fs-0830b546aab35a39b`, mounted by the school on every node at
  `/mnt/efs` (`/etc/fstab`: `fs-0830b546aab35a39b:/ /mnt/efs efs _netdev,tls 0 0`,
  efs-utils with TLS — stunnel on 127.0.0.1).
- Instance profile `kubequest2-group-02-ec2-profile` (role
  `kubequest2-group-02-ec2-role`): **no EFS API rights**
  (`elasticfilesystem:DescribeFileSystems` / `DescribeAccessPoints` denied),
  same for the student SSO role → static provisioning only.
```

- [x] **Step 3: `infra/ansible/README.md`** — add a section "Running from mother over Tailscale (default)" before "Provisioning the cluster":

```markdown
## Running from mother over Tailscale (default)

Prerequisites on mother (WSL, clone `~/kube-project`, never `/mnt/d`):
Tailscale signed in, `secrets/kube_project_id_ed25519` present, and
`ansible-galaxy collection install -r requirements.yml`.

    cd ~/kube-project/infra/ansible
    ansible -i inventory/hosts-tailscale.ini all -m ping
    ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml
    export KUBECONFIG=$PWD/fetched/kubeconfig-tailscale
    kubectl get nodes

The playbook also bootstraps GitOps (role `gitops-bootstrap`): it installs
ArgoCD and the root Application, then everything else is reconciled from
`infra/gitops` on branch `main` (see `infra/gitops/README.md`).

**Sealed Secrets key**: the first run saves the controller's key to
`secrets/sealed-secrets-key.yaml` (gitignored); later runs restore it before
the controller starts so the SealedSecrets in Git stay decryptable. Back this
file up. If you also run from kube-1 (fallback below), copy the same file into
kube-1's `secrets/` too.

The SSM-only flow below (`inventory/hosts.ini`, run on kube-1) remains the
fallback when Tailscale is unavailable.
```

- [x] **Step 4: Sub-project 1 plan** — in "Follow-up work (not yet implemented)", replace "from the laptop" / "the laptop" with "from the operator PC (mother)" and add at the top of that section: "**Superseded:** implemented by sub-project 2, phase 0 — see `2026-10-02-gitops-foundation-plan.md` Tasks 2–4."

- [x] **Step 5: Commit** (once all four are approved and written)

```bash
git add docs/superpowers/PROJECT-NOTES.md infra/ansible/DISCOVERY.md infra/ansible/README.md docs/superpowers/plans/2026-09-21-infra-bootstrap-plan.md
git commit -m "docs: record node capacity, EFS, mother/Tailscale workflow and GitOps bootstrap

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 17: Live rollout and verification (AWS session required)

**Files:**
- Create: `infra/gitops/cluster/overlays/kube-prometheus-stack/sealed/grafana-admin.yaml`, `sealed/alertmanager-discord.yaml`
- Modify: `infra/gitops/cluster/overlays/kube-prometheus-stack/kustomization.yaml`
- Modify: `infra/gitops/cluster/shared/common/kustomization.yaml` (staging → prod, last step)
- Modify: this plan (status)

**Interfaces:**
- Consumes: everything above; VMs running; mother on Tailscale.
- Produces: the running platform, verified against every check of the spec's "Vérification" section.

- [ ] **Step 1: Publish the repo to `main`** (ArgoCD reads GitHub)

First time only: merge the feature branch in `D:\Projet Kube` (`git switch main && git merge --no-ff feat/gitops-foundation`). Then, from WSL:
```bash
git -C ~/kube-project pull winrepo main
git -C ~/kube-project push origin main
```

- [ ] **Step 2: Reachability and current state**

```bash
cd ~/kube-project/infra/ansible
ansible -i inventory/hosts-tailscale.ini all -m ping
ssh kube1 'kubectl get nodes -o wide'
```
Expected: 3 × `pong`; 3 nodes `Ready`; kube-2/kube-3 private IPs still `10.0.0.80`/`10.0.0.93` (else update both inventories first).

- [ ] **Step 3: Validate the rendered kubeadm config on kube-1 before applying anything**

```bash
ansible -i inventory/hosts-tailscale.ini kube-1 -b -m ansible.builtin.template -a "src=roles/kubeadm-init/templates/kubeadm-config.yaml.j2 dest=/etc/kubernetes/kubeadm-config.yaml mode=0600"
ssh kube1 'sudo kubeadm config validate --config /etc/kubernetes/kubeadm-config.yaml'
```
Expected: `ok` from `kubeadm config validate`.

- [ ] **Step 3b: Snapshot the control plane configuration before changing it**

`kubeadm-reconfigure` regenerates the API server certificate and the static
pod manifests. Keep a copy of `/etc/kubernetes` on kube-1 (root-only, never
copied to mother or Git: it holds the cluster's private keys) to roll back if
needed:
```bash
ssh kube1 'sudo tar -czf /root/etc-kubernetes-before-gitops.tgz -C / etc/kubernetes && sudo ls -lh /root/etc-kubernetes-before-gitops.tgz'
```
Expected: the archive is listed (a few dozen KB). Rollback, if ever needed:
`sudo tar -xzf /root/etc-kubernetes-before-gitops.tgz -C /` then
`sudo systemctl restart kubelet`.

- [ ] **Step 3c: Rebuild the cluster on Kubernetes 1.36 (destructive)**

The existing cluster runs 1.31 (out of support). It hosts no application yet,
so it is rebuilt from scratch rather than upgraded minor by minor. Manual and
deliberate on purpose. `secrets/` (SSH key) is untouched; Step 3b's archive
stays on kube-1 as a record.
```bash
ansible -i inventory/hosts-tailscale.ini all -b -m ansible.builtin.command -a "kubeadm reset -f"
ansible -i inventory/hosts-tailscale.ini all -b -m ansible.builtin.command -a "dnf remove -y --disableexcludes=all kubelet kubeadm kubectl"
ansible -i inventory/hosts-tailscale.ini all -b -m ansible.builtin.file -a "path=/etc/cni/net.d state=absent"
ansible -i inventory/hosts-tailscale.ini all -b -m ansible.builtin.reboot
```
Why each line: `kubeadm reset` tears the cluster down on each node; the 1.31
packages must go because role `kube-pkgs` installs with `state: present` and
excludes them in `dnf.conf` (hence `--disableexcludes`); the old Calico CNI
config is removed; the reboot clears the old cluster's iptables rules. Do
**not** flush iptables by hand: Tailscale's rules live there too.
Expected: every command succeeds on the 3 nodes; after the reboot,
`ansible -i inventory/hosts-tailscale.ini all -m ping` answers `pong`
(Tailscale comes back on its own on kube-1).

- [ ] **Step 4: Run the playbook**

```bash
ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml
```
Expected: completes; the API server restarts once (a few seconds); the last tasks wait for the Sealed Secrets key (wave -2) and save `secrets/sealed-secrets-key.yaml`. Back that file up (password manager / safe storage).

- [ ] **Step 5: Phase 0 checks**

```bash
export KUBECONFIG=$PWD/fetched/kubeconfig-tailscale
kubectl get nodes
kubectl describe nodes -l node-role.kubernetes.io/control-plane | grep Taints
kubectl -n kube-system get pod -l component=kube-apiserver -o yaml | grep service-node-port-range
kubectl get nodes -o custom-columns=NAME:.metadata.name,ALLOC_MEM:.status.allocatable.memory
```
Expected: nodes listed **through Tailscale** (SAN OK); `Taints: <none>`; `--service-node-port-range=80-32767`; allocatable memory ≈ 400 Mi lower than capacity.

- [ ] **Step 6: Seal the monitoring secrets** (controller is up after wave -2)

From `~/kube-project/infra/gitops`:
```bash
mkdir -p cluster/overlays/kube-prometheus-stack/sealed
read -rsp 'Grafana admin password: ' GRAFANA_PASSWORD; echo
kubectl create secret generic grafana-admin -n monitoring --dry-run=client -o yaml \
  --from-literal=admin-user=admin --from-literal=admin-password="$GRAFANA_PASSWORD" \
  | kubeseal --controller-name sealed-secrets-controller --controller-namespace sealed-secrets -o yaml \
  > cluster/overlays/kube-prometheus-stack/sealed/grafana-admin.yaml
read -rsp 'Discord webhook URL: ' DISCORD_WEBHOOK_URL; echo
kubectl create secret generic alertmanager-discord -n monitoring --dry-run=client -o yaml \
  --from-literal=webhook-url="$DISCORD_WEBHOOK_URL" \
  | kubeseal --controller-name sealed-secrets-controller --controller-namespace sealed-secrets -o yaml \
  > cluster/overlays/kube-prometheus-stack/sealed/alertmanager-discord.yaml
unset GRAFANA_PASSWORD DISCORD_WEBHOOK_URL
```
Add them to `cluster/overlays/kube-prometheus-stack/kustomization.yaml` (replace the comment):
```yaml
resources:
  - ../../../components/kube-prometheus-stack
  - sealed/grafana-admin.yaml
  - sealed/alertmanager-discord.yaml
```
Validate, commit, publish:
```bash
scripts/validate.sh
git add cluster/overlays/kube-prometheus-stack
git commit -m "infra(gitops): add sealed Grafana admin and Discord webhook secrets

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
(Commit in `D:\Projet Kube`, then Step 1's two commands.) Keep the Grafana password in a password manager.

- [ ] **Step 7: Watch the waves converge**

```bash
kubectl -n argocd get applications -w
```
Expected: in order, `sealed-secrets`/`local-path`/`efs-csi` → `traefik`/`cert-manager` → `cert-manager-issuers`/`argocd` → `headlamp` → `kube-prometheus-stack` → `loki`/`alloy`, each reaching `Synced` + `Healthy`; `root` ends `Synced`/`Healthy`.
If an app sticks, `kubectl -n argocd get application <name> -o yaml | yq '.status.conditions, .status.operationState.message'`.

- [ ] **Step 8: Network/TLS checks**

```bash
curl -sI http://grafana.35-181-88-225.sslip.io | head -3
kubectl get certificate -A
openssl s_client -connect 35.181.88.225:443 -servername grafana.35-181-88-225.sslip.io </dev/null 2>/dev/null | openssl x509 -noout -issuer
```
Expected: `301`/`308` redirect to `https://`; all certificates `READY True`; issuer contains `(STAGING)`.
**If a certificate stays not Ready** with HTTP-01 errors: `kubectl describe challenge -A`. If the challenge request gets a TLS/404 error because of the global redirect, remove `ports.web.redirections` from `components/traefik/values.yaml` and instead add, in `cluster/shared/common`, an Ingress annotation `traefik.ingress.kubernetes.io/router.middlewares: traefik-redirect-https@kubernetescrd` backed by a Traefik `Middleware` `redirect-https` (`redirectScheme: {scheme: https, permanent: true}`) in `components/traefik` — the cert-manager solver Ingress then stays plain HTTP.

- [ ] **Step 9: Storage, ArgoCD, Headlamp checks**

```bash
kubectl get sc
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
kubectl create token headlamp-admin -n headlamp --duration=8h
```
Expected: `local-path (default)` and `efs`. Log in to `https://argocd.35-181-88-225.sslip.io` (admin) and `https://headlamp.35-181-88-225.sslip.io` (token); the `argocd` Application is `Synced` inside ArgoCD.
EFS smoke test (applied by hand, then deleted):
```bash
cat <<'EOF' | kubectl apply -f -
apiVersion: v1
kind: PersistentVolume
metadata: {name: efs-smoke-test}
spec:
  capacity: {storage: 1Gi}
  accessModes: [ReadWriteMany]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: efs
  mountOptions: [tls]
  csi:
    driver: efs.csi.aws.com
    volumeHandle: "fs-0830b546aab35a39b:/kube-project"
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: efs-smoke-test, namespace: default}
spec:
  accessModes: [ReadWriteMany]
  storageClassName: efs
  volumeName: efs-smoke-test
  resources: {requests: {storage: 1Gi}}
---
apiVersion: v1
kind: Pod
metadata: {name: efs-smoke-test, namespace: default}
spec:
  restartPolicy: Never
  containers:
    - name: writer
      image: busybox
      command: ["sh", "-c", "date > /data/efs-smoke-test.txt && cat /data/efs-smoke-test.txt"]
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {cpu: 100m, memory: 32Mi}
      volumeMounts: [{name: data, mountPath: /data}]
  volumes:
    - name: data
      persistentVolumeClaim: {claimName: efs-smoke-test}
EOF
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/efs-smoke-test --timeout=120s && kubectl logs efs-smoke-test
ssh kube2 'cat /mnt/efs/kube-project/efs-smoke-test.txt'
kubectl delete pod/efs-smoke-test pvc/efs-smoke-test pv/efs-smoke-test
ssh kube1 'sudo rm /mnt/efs/kube-project/efs-smoke-test.txt'
```
Expected: the date written by the pod is read back on kube-2 from the school mount.

- [ ] **Step 10: Observability checks**

```bash
kubectl -n monitoring port-forward svc/prometheus-operated 9090 &
curl -s 'http://localhost:9090/api/v1/targets?state=active' | yq -p json '.data.activeTargets[] | select(.health != "up") | .labels.job'
curl -s 'http://localhost:9090/api/v1/alerts' | yq -p json '.data.alerts[] | select(.state == "firing") | .labels.alertname'
kill %1
```
Expected: no target listed as not `up` (etcd, scheduler, controller-manager, kube-proxy included); only `Watchdog` firing. (`prometheus-operated` is the Service the Prometheus Operator always creates.)
Discord test alert:
```bash
cat <<'EOF' | kubectl apply -f -
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata: {name: discord-smoke-test, namespace: monitoring}
spec:
  groups:
    - name: smoke
      rules:
        - alert: DiscordSmokeTest
          expr: vector(1)
          labels: {severity: warning}
          annotations: {summary: "Test alert from kube-project"}
EOF
```
Expected: a `DiscordSmokeTest` message in the Discord channel within ~2–3 min. Then `kubectl -n monitoring delete prometheusrule discord-smoke-test`.
Grafana (`https://grafana.35-181-88-225.sslip.io`, admin + sealed password): "Kubernetes / Compute Resources / Node" dashboard shows data; Explore → Loki → `{namespace="kube-system"}` returns logs.

- [ ] **Step 11: Measure and calibrate resources**

In Grafana Explore (Prometheus):
```
sum by (namespace, pod) (container_memory_working_set_bytes{container!=""})
```
Compare with the requests in the spec's budget table; if a component runs well above its request (or near its limit), adjust its `values.yaml`, validate, commit, publish.

- [ ] **Step 12: Idempotence and key restore**

```bash
cd ~/kube-project/infra/ansible
ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml | tail -5
```
Expected: `changed=0` on every host.
Key restore test (simulates a fresh cluster's missing key):
```bash
kubectl -n sealed-secrets delete secret -l sealedsecrets.bitnami.com/sealed-secrets-key
ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml | tail -5
kubectl -n sealed-secrets rollout restart deployment sealed-secrets-controller
kubectl -n monitoring delete secret grafana-admin alertmanager-discord
kubectl -n monitoring get sealedsecrets
kubectl -n monitoring get secret grafana-admin alertmanager-discord
```
Expected: the re-run changes only the key-restore task; after the controller restart, the two Secrets are re-created from the SealedSecrets in Git (`SYNCED True`, no `ErrUnsealFailed`).

- [ ] **Step 13: After a nightly shutdown**

Next morning, after starting the VMs: all Applications `Healthy` again, Prometheus still shows yesterday's data (local-path PVC), no OOMKilled pods (`kubectl get pods -A | grep -i oom`).

- [ ] **Step 14: Switch to Let's Encrypt prod**

In `cluster/shared/common/kustomization.yaml`, `letsencrypt-staging` → `letsencrypt-prod`; `scripts/validate.sh`; commit; publish (Step 1). Expected: certificates re-issued (`kubectl get certificate -A` Ready), browser shows a trusted padlock on the three hosts.

- [ ] **Step 15: Mark the plan complete**

Update this plan's **Status** line to `COMPLETE` (with date and any deviation found during the rollout), commit, publish.
