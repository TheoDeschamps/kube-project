# Infra bootstrap — Ansible

Provisions a 3-node kubeadm cluster (kube-1 control plane, kube-2/kube-3
workers) on the AWS VMs provided for the Kube project. Nodes run Amazon
Linux 2023 (arm64).

## Two ways to run Ansible

The security group only opens ports 80/443 to the internet — port 22 and the
API server (6443) are never public, by design (the subject routes access
through SSM instead of public SSH), and the school-managed security group
cannot be changed. The student IAM role also only allows the base interactive
SSM session. So nothing is reachable directly from the operator PC; there are
two transports:

- **Default — from the operator PC "mother" over Tailscale**
  (`inventory/hosts-tailscale.ini`): kube-1 is reached at its Tailscale IP,
  kube-2/kube-3 through kube-1. See "Running from mother over Tailscale".
- **Fallback — on kube-1 itself over SSM** (`inventory/hosts.ini`): no
  Tailscale needed, e.g. for the very first bootstrap of a brand new
  environment. kube-1 reaches kube-2/kube-3 over their private VPC IPs; files
  get onto kube-1 by `git clone`-ing this repo from GitHub. See "First-time
  setup" and "Provisioning the cluster" below.

## Prerequisites

- AWS CLI v2 configured for SSO (`aws sso login`) — used from the operator PC
  only for discovery and opening SSM sessions, never to reach the nodes
  directly.
- `session-manager-plugin` installed locally, to open
  `aws ssm start-session --target <instance-id>`.

## Running from mother over Tailscale (default)

Prerequisites on mother (WSL, clone `~/kube-project`, never `/mnt/d` — DrvFs
breaks SSH key permissions):
- Tailscale signed in; kube-1 reachable at `100.114.21.88`.
- `secrets/kube_project_id_ed25519` present (gitignored, copy it once).
- `ansible-galaxy collection install -r requirements.yml`.
- `kubectl` 1.36 (Kubernetes apt repo `v1.36`).
- For `ssh kube1` / `ssh kube2` from WSL itself: copy `ssh-config.example`
  into WSL's `~/.ssh/config` too (the Windows `~/.ssh/config` is not seen by
  WSL). Ansible does not need it: the inventory carries its own ProxyCommand.

```bash
cd ~/kube-project/infra/ansible
ansible -i inventory/hosts-tailscale.ini all -m ping
ansible-playbook -i inventory/hosts-tailscale.ini playbooks/site.yml
export KUBECONFIG=$PWD/fetched/kubeconfig-tailscale
kubectl get nodes
```

The playbook ends by bootstrapping GitOps (role `gitops-bootstrap`): it
installs ArgoCD and the root Application; everything else is then reconciled
from `infra/gitops` on branch `main` (see `infra/gitops/README.md`).

**Sealed Secrets key**: the first run saves the controller's key to
`secrets/sealed-secrets-key.yaml` (gitignored); later runs restore it before
the controller starts so the SealedSecrets in Git stay decryptable. **Back
this file up** (it is a private key). If you also run from kube-1 (fallback),
copy the same file into kube-1's `secrets/` too.

## First-time setup (once per environment)

1. Run the discovery steps in `DISCOVERY.md` to confirm instance IDs, IPs
   and the OS family, and to tag the instances `Project=kube`.
2. Generate the project SSH keypair **locally** (`secrets/` is gitignored):
   ```bash
   ssh-keygen -t ed25519 -f secrets/kube_project_id_ed25519 -C kube-project -N ""
   ```
3. Deploy the public key to all 3 nodes via an interactive SSM session (the
   automated `scripts/bootstrap-ssh-keys.sh` needs `ssm:SendCommand`, which
   the student role does not have — do this manually instead):
   ```bash
   aws ssm start-session --target <instance-id>
   ```
   Inside the session (connects as `ssm-user`):
   ```bash
   sudo mkdir -p /home/ec2-user/.ssh
   echo '<contents of secrets/kube_project_id_ed25519.pub>' | sudo tee -a /home/ec2-user/.ssh/authorized_keys
   sudo sort -u -o /home/ec2-user/.ssh/authorized_keys /home/ec2-user/.ssh/authorized_keys
   sudo chown -R ec2-user:ec2-user /home/ec2-user/.ssh
   sudo chmod 700 /home/ec2-user/.ssh
   sudo chmod 600 /home/ec2-user/.ssh/authorized_keys
   ```
   Repeat for `kube-1`, `kube-2`, `kube-3`.
4. Push this repo to a GitHub remote (public, so `kube-1` can clone it with
   no extra auth setup).
5. Open an SSM session on `kube-1`, switch to `ec2-user` (has passwordless
   sudo on this AMI), clone the repo, and copy the **private** key onto
   `kube-1` (paste its contents the same way as the public key above, into
   `~/kube-project/infra/ansible/secrets/kube_project_id_ed25519`, then
   `chmod 600` it):
   ```bash
   aws ssm start-session --target <kube-1-instance-id>
   sudo su - ec2-user
   git clone https://github.com/<you>/kube-project.git
   cd kube-project/infra/ansible
   mkdir -p secrets
   # paste the private key into secrets/kube_project_id_ed25519, then:
   chmod 600 secrets/kube_project_id_ed25519
   ```
6. Install Ansible and its collections **on kube-1**:
   ```bash
   sudo dnf install -y ansible-core
   ansible-galaxy collection install -r requirements.yml
   ```

## Provisioning the cluster

From the SSM session on `kube-1`, as `ec2-user`, in `~/kube-project/infra/ansible`:

```bash
ansible-inventory --graph        # sanity check: control_plane + workers groups
ansible all -m ping               # sanity check: connectivity (kube-1 local, kube-2/3 over SSH)
ansible-playbook playbooks/site.yml
```
The playbook is safe to re-run — it's idempotent and won't disrupt a running
cluster.

## Access over Tailscale (day-to-day SSH)

SSM sessions work but are clunky for everyday use (no scp, no ProxyJump, one
command at a time). Tailscale gives normal `ssh`/`scp` access instead,
without opening anything in the security group — it tunnels over its own
encrypted network, independent of the VPC.

1. **On `kube-1`** (over an SSM session, as `ec2-user`):
   ```bash
   curl -fsSL https://tailscale.com/install.sh | sh
   sudo tailscale up --advertise-tags=tag:kube-project
   ```
   Open the URL it prints to link the device to your tailnet, tagged
   `tag:kube-project`. Using a dedicated tag (rather than leaving the device
   untagged) keeps it a distinct, individually shareable identity in the
   tailnet, separate from whatever else runs on that account.
2. **In your tailnet's ACL** (`https://login.tailscale.com/admin/acls`), add
   a grant allowing your own device(s) to reach it, e.g.:
   ```json
   {"src": ["autogroup:member"], "dst": ["tag:kube-project"], "ip": ["*"]}
   ```
   Careful: **once a device itself carries a tag, it no longer matches
   `autogroup:member`** as a source in grants — only rules naming that tag
   explicitly apply to it. If the machine you're connecting *from* is also
   tagged, use its tag as `src` instead of `autogroup:member`.
3. **Install the Tailscale client** on your own machine and sign in to the
   same tailnet.
4. **SSH config**: copy [`ssh-config.example`](ssh-config.example) into your
   own `~/.ssh/config` (or `C:\Users\<you>\.ssh\config` on Windows), and
   replace `<PATH_TO_PRIVATE_KEY>` with your local path to
   `secrets/kube_project_id_ed25519`. Then `ssh kube1` / `ssh kube2` /
   `ssh kube3` just work (kube2/kube3 are reached via a `ProxyJump` through
   kube1, since only kube1 is on Tailscale and they have no stable public
   IP).
   - **Windows only**: the OpenSSH client rejects world-readable files.
     After creating/editing the config or key, run:
     ```powershell
     icacls "<path>" /inheritance:r
     icacls "<path>" /grant:r "$($env:USERNAME):(F)"
     ```
5. **Sharing with teammates**: don't invite them to your whole tailnet (that
   would expose whatever else is on that account). Instead, use Tailscale's
   per-device **"Share"** feature (admin console → the kube-1 device, listed
   under its AWS-assigned hostname, e.g. `ip-10-0-0-49` → Share) to give each
   teammate access to just that one machine.

## Known operational caveats

- `kube-2`/`kube-3`'s private IPs are recorded in `inventory/hosts.ini`. If
  they change after the nightly shutdown/restart (to be confirmed in
  practice — the subject says private IPs are stable "inside the VPC"),
  update that file by hand before re-running the playbook.
- The instances can occasionally fail to start with
  `InsufficientInstanceCapacity` (observed for `t4g.medium` in `eu-west-3a`,
  including one instance that failed to start on its own for a while even
  after the others succeeded). This is an AWS-side capacity shortage, not
  fixable from the client side — retry later, or escalate to module staff
  if it persists, since other groups sharing the same capacity pool are
  likely affected too.
- To pull later changes made to this repo from the operator PC, run
  `git pull` inside `~/kube-project` on `kube-1` (over its own SSM session).
