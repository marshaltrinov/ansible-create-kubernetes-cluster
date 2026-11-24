# Ansible Kubernetes Cluster Deployment

Production-ready, idempotent Ansible project to deploy **Kubernetes v1.33** clusters using `kubeadm` and `containerd`. Supports both development (single control plane) and production (HA with 3 control planes + VIP) environments.

## Architecture

### Development Environment (`inventories/dev`)
- **Control Plane + etcd (1 node)**: Runs Kubernetes control plane components and stacked etcd
- **Worker Nodes (3 nodes)**: Runs workloads only
- **Load Balancing**: Direct connection to single control plane node IP (no VIP/HAProxy)

### Production Environment (`inventories/prod`)
- **Control Plane + etcd + HAProxy + Keepalived (3 nodes)**: Stacked HA topology
  - Each node runs: Kubernetes Control Plane (`kube-apiserver`, `kube-controller-manager`, `kube-scheduler`) + stacked `etcd`
  - **HAProxy**: Load balances TCP traffic on port 6443 across all 3 API servers
  - **Keepalived**: Manages Virtual IP (VIP) for `controlPlaneEndpoint` — no single point of failure
- **Worker Nodes (1+ nodes)**: Runs workloads (control plane taints remain active on masters)

## Prerequisites

- Ansible 2.12+ on control machine
- SSH access to all nodes as user with passwordless sudo (configured in inventory)
- Rocky Linux 9 / RHEL 9 / AlmaLinux 9 on target nodes
- Network connectivity between all nodes
- For production: VLAN/subnet supporting VRRP (Keepalived) and VIP

## Quick Start

### 1. Configure Inventory

**Development:**
```bash
# Edit inventories/dev/hosts.ini with your actual IPs
vim inventories/dev/hosts.ini
```

**Production:**
```bash
# Edit inventories/prod/hosts.ini with your actual IPs
vim inventories/prod/hosts.ini

# For production, encrypt sensitive values with Ansible Vault:
ansible-vault encrypt_string 'your-strong-keepalived-pass' --name 'vault_keepalived_auth_pass'
ansible-vault encrypt_string 'your-strong-haproxy-pass' --name 'vault_haproxy_stats_password'
# Then update inventories/prod/group_vars/all.yml to reference vault variables
```

### 2. Run Pre-deployment Validation (Recommended)

```bash
# Syntax check
ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --syntax-check

# Lint check (requires ansible-lint)
ansible-lint deploy-cluster.yml

# Dry run (check mode)
ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --check --diff
```

### 3. Deploy Development Cluster

```bash
# Deploy dev cluster (single control plane, 3 workers)
ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml
```

### 4. Verify Cluster Health

```bash
# Get kubeconfig (auto-fetched to ~/.kube/config-k8s-dev)
export KUBECONFIG=~/.kube/config-k8s-dev

# Verify nodes
kubectl get nodes -o wide

# Verify all pods
kubectl get pods -A -o wide

# Verify control plane components
kubectl get componentstatuses

# Test workload deployment
kubectl run test-nginx --image=nginx --restart=Never
kubectl get pods -o wide
```

### 5. Deploy Production Cluster (HA)

```bash
# Deploy prod cluster (3 control planes with VIP, 1+ workers)
ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml
```

### 6. Verify Production HA

```bash
# Get kubeconfig (auto-fetched to ~/.kube/config-k8s-prod)
export KUBECONFIG=~/.kube/config-k8s-prod

# Verify nodes
kubectl get nodes -o wide

# Verify HAProxy stats via VIP
curl -u admin:your-password http://10.10.0.20:9000/stats

# Test API via VIP
kubectl --server=https://10.10.0.20:6443 get nodes

# Verify VIP is bound on one control plane
ssh soa@k8s-prod-cp01 "ip addr show | grep 10.10.0.20"
```

## Re-run Safety

Playbooks are **fully idempotent** — safe to re-run anytime:
- Detects existing cluster state via `/etc/kubernetes/admin.conf`
- Generates fresh join tokens on-the-fly for new nodes
- Skips initialization if cluster already exists
- Only applies changes when configuration differs

## Project Structure

```
ansible-create-kubernetes-cluster/
├── ansible.cfg                 # Ansible configuration
├── site.yml                    # Main entry point
├── README.md                   # This file
├── inventories/
│   ├── dev/
│   │   ├── hosts.ini           # Dev inventory (1 CP, 3 workers)
│   │   └── group_vars/all.yml  # Dev variable overrides
│   └── prod/
│       ├── hosts.ini           # Prod inventory (3 CP + VIP, 1 worker)
│       └── group_vars/all.yml  # Prod variable overrides
├── group_vars/
│   └── all.yml                 # Global defaults (all environments)
└── roles/
    ├── common/                 # OS baseline (all nodes)
    ├── containerd/             # Container runtime (all nodes)
    ├── ha_lb/                  # HAProxy + Keepalived (prod CP only)
    ├── kubernetes/             # kubeadm, kubelet, kubectl (all nodes)
    ├── k8s_init/               # Initialize first control plane + CNI
    └── k8s_join/               # Join control planes and workers
```

## Key Variables

### Global (`group_vars/all.yml`)
| Variable | Default | Description |
|----------|---------|-------------|
| `kubernetes_version` | `1.33.1` | Exact K8s version to deploy |
| `containerd_version` | `1.7.13` | Containerd version |
| `containerd_sandbox_image` | `registry.k8s.io/pause:3.10` | Pause image for K8s 1.33 |
| `pod_network_cidr` | `10.244.0.0/16` | Pod network CIDR |
| `service_cidr` | `10.96.0.0/12` | Service CIDR |
| `cni_plugin` | `calico` | CNI plugin (calico/cilium) |
| `ha_enabled` | `false` | Enable HA (set true in prod) |

### Dev Override (`inventories/dev/group_vars/all.yml`)
```yaml
ha_enabled: false
cluster_name: "k8s-dev"
control_plane_endpoint: "10.10.0.11:6443"
```

### Prod Override (`inventories/prod/group_vars/all.yml`)
```yaml
ha_enabled: true
cluster_name: "k8s-prod"
control_plane_endpoint: "10.10.0.20:6443"
keepalived_vip: "10.10.0.20"
keepalived_interface: "eth0"
```

## Inventory Format

### Development (`inventories/dev/hosts.ini`)
```ini
[control_plane]
k8s-dev-cp01 ansible_host=192.168.122.101 node_ip=10.10.0.11

[workers]
k8s-dev-w01 ansible_host=192.168.122.111 node_ip=10.10.0.12
k8s-dev-w02 ansible_host=192.168.122.112 node_ip=10.10.0.13
k8s-dev-w03 ansible_host=192.168.122.113 node_ip=10.10.0.14

[k8s_cluster:children]
control_plane
workers

[k8s_cluster:vars]
ansible_user=soa
ansible_become=true
ha_enabled=false
```

### Production (`inventories/prod/hosts.ini`)
```ini
[control_plane]
k8s-prod-cp01 ansible_host=192.168.122.201 node_ip=10.10.0.21 vip_ip=10.10.0.20
k8s-prod-cp02 ansible_host=192.168.122.202 node_ip=10.10.0.22 vip_ip=10.10.0.20
k8s-prod-cp03 ansible_host=192.168.122.203 node_ip=10.10.0.23 vip_ip=10.10.0.20

[workers]
k8s-prod-w01 ansible_host=192.168.122.211 node_ip=10.10.0.24

[k8s_cluster:children]
control_plane
workers

[k8s_cluster:vars]
ansible_user=soa
ansible_become=true
ha_enabled=true
keepalived_vip=10.10.0.20
```

## Execution Flow

```
deploy-cluster.yml Execution Order:
├── 1. common role (ALL nodes)
│   ├── Disable swap
│   ├── Load kernel modules (overlay, br_netfilter)
│   ├── Apply sysctl (bridge-nf-call-iptables, ip_forward)
│   ├── Install base packages (chrony, iproute-tc, etc.)
│   ├── Configure time sync (chrony + Google NTP)
│   └── Verify OS baseline
│
├── 2. containerd role (ALL nodes)
│   ├── Install containerd.io from Docker repo
│   ├── Configure config.toml (SystemdCgroup=true, pause image)
│   └── Verify containerd CRI
│
├── 3. kubernetes role (ALL nodes)
│   ├── Add pkgs.k8s.io v1.33 repo
│   ├── Install kubeadm/kubelet/kubectl (pinned)
│   ├── Configure kubelet (cgroup-driver=systemd)
│   └── Verify versions
│
├── 4. ha_lb role (CONTROL PLANE only, when ha_enabled=true)
│   ├── Install & configure HAProxy (TCP 6443, health checks)
│   ├── Install & configure Keepalived (VIP, VRRP, track HAProxy)
│   └── Verify VIP + API reachable via VIP
│
├── 5. k8s_init role (CONTROL PLANE[0] only, when not initialized)
│   ├── kubeadm init with config (controlPlaneEndpoint, CIDRs)
│   ├── Fetch kubeconfig to control machine
│   ├── Install Calico CNI (pod CIDR match)
│   ├── Generate join tokens (control-plane + worker)
│   └── Verify cluster (nodes Ready, pods Running)
│
└── 6. k8s_join role (CONTROL PLANE[1:] + WORKERS)
    ├── Join additional control planes (--control-plane)
    ├── Join worker nodes
    └── Verify all nodes Ready
```

## Idempotency Patterns Used

| Pattern | Usage |
|---------|-------|
| `stat` + `when: not exists` | Check `/etc/kubernetes/admin.conf` before init |
| `command` + `register` + `changed_when` | Generate join tokens dynamically |
| `blockinfile` with `marker` | Config file management |
| `template` with `backup: true` | Config files (only update if changed) |
| `systemd` with `enabled/started` | Service management |
| Handlers with `flush_handlers` | Ordered service restarts |

## Troubleshooting

### Common Issues

**1. Swap not disabled:**
```bash
# Verify
swapon --show
# Fix: playbook handles this automatically
```

**2. Kernel modules not loaded:**
```bash
# Verify
lsmod | grep -E "overlay|br_netfilter"
# Fix: playbook handles this automatically
```

**3. Containerd CRI not working:**
```bash
# Verify
crictl info
systemctl status containerd
# Check config: cat /etc/containerd/config.toml | grep SystemdCgroup
```

**4. Join token expired:**
```bash
# Playbook generates fresh tokens automatically on re-run
# Or manually: kubeadm token create --print-join-command
```

**5. VIP not failing over (prod):**
```bash
# Check Keepalived logs
journalctl -u keepalived -f
# Check HAProxy health
curl -u admin:pass http://VIP:9000/stats
```

### Logs to Check

```bash
# Kubelet
journalctl -u kubelet -f

# Containerd
journalctl -u containerd -f

# HAProxy
journalctl -u haproxy -f

# Keepalived
journalctl -u keepalived -f

# Kubernetes API server (on control planes)
kubectl logs -n kube-system kube-apiserver-<node-name>
```

## Security Notes

### Production Hardening
- **Use Ansible Vault** for all passwords: `keepalived_auth_pass`, `haproxy_stats_password`
- **Rotate certificates** regularly: `kubeadm certs renew all`
- **Enable audit logging** (configured in kubeadm config)
- **Restrict API server access** via firewall rules
- **Use RBAC** for all cluster access
- **Enable Pod Security Standards** or Kyverno/OPA Gatekeeper

### Network Policies
```bash
# Apply default deny network policy (Calico)
kubectl apply -f https://raw.githubusercontent.com/projectcalico/calico/v3.27.3/manifests/tigera-operator.yaml
```

## Customization

### Change Kubernetes Version
Edit `group_vars/all.yml`:
```yaml
kubernetes_version: "1.33.2"
kubernetes_version_major_minor: "1.33"
```

### Change CNI Plugin
Edit `group_vars/all.yml`:
```yaml
cni_plugin: "cilium"  # Requires additional Cilium manifests
```

### Change Pod/Service CIDR
Edit environment-specific `group_vars/all.yml`:
```yaml
pod_network_cidr: "10.200.0.0/16"
service_cidr: "10.100.0.0/16"
```

### Add More Workers
Add entries to `[workers]` section in inventory:
```ini
[workers]
k8s-prod-w01 ansible_host=... node_ip=...
k8s-prod-w02 ansible_host=... node_ip=...
```

## Validation Commands

```bash
# Full cluster health check
kubectl get nodes -o wide
kubectl get pods -A -o wide
kubectl get componentstatuses
kubectl top nodes
kubectl top pods -A

# Network connectivity test
kubectl run -i --rm --restart=Never net-test --image=nicolaka/netshoot -- /bin/bash -c "ping -c 3 kubernetes.default.svc.cluster.local"

# DNS test
kubectl run -i --rm --restart=Never dns-test --image=busybox -- nslookup kubernetes.default
```

## License

MIT License — Feel free to use and modify for your infrastructure.

---

**Generated with patterns from the Redis Cluster Ansible project** — reusable VM provisioning, SSH, networking, and idempotency conventions.