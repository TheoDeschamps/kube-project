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
