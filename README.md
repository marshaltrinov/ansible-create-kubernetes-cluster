# Ansible Kubernetes Cluster Deployment

Production-ready, idempotent Ansible project to deploy **Kubernetes v1.33** clusters using `kubeadm` and `containerd`. Supports both development (single control plane) and production (HA with 3 control planes + VIP) environments.

---

## Quick Links

| Document | Purpose |
|----------|---------|
| [Architecture Deep Dive](docs/architecture.md) | Design decisions, dev vs prod comparison, network topology |
| [Operations Runbook](docs/runbook.md) | Day-to-day procedures: deploy, scale, upgrade, backup, troubleshoot |
| [Utility Scripts](docs/scripts.md) | Non-deployment scripts (e.g., VM snapshot revert) |

---

## Dev vs Prod at a Glance

| Aspect | Development | Production |
|--------|-------------|------------|
| **Control Planes** | 1 | 3 (stacked HA) |
| **Workers** | 3 | 1+ |
| **HA** | ❌ None | ✅ HAProxy + Keepalived VIP |
| **API Endpoint** | Direct `10.10.0.11:6443` | VIP `10.20.0.20:64430` |
| **Load Balancer** | None | HAProxy (TCP 64430) |
| **Secrets** | Plain text | Ansible Vault required |
| **Use Case** | Local testing, CI/CD | Production workloads |

---

## Architecture Overview

### Development
```mermaid
graph LR
    DevClient["kubectl Client\n~/.kube/config-k8s-dev"]
    DevCNI["Calico CNI VXLAN\nPod CIDR 10.244.0.0/16\nService CIDR 10.96.0.0/12"]
    
    subgraph DevCP["CP: k8s-dev-cp01\n10.10.0.11"]
        DevAPI["kube-apiserver :6443"]
        DevETCD["etcd"]
        DevSCHED["kube-scheduler"]
        DevCM["kube-controller-manager"]
        DevKLET["kubelet"]
        DevCR["containerd"]
    end
    
    subgraph DevWorkers["Workers (3x)"]
        DevW1["k8s-dev-w01\n10.10.0.12\nkubelet, kube-proxy, containerd"]
        DevW2["k8s-dev-w02\n10.10.0.13\nkubelet, kube-proxy, containerd"]
        DevW3["k8s-dev-w03\n10.10.0.14\nkubelet, kube-proxy, containerd"]
    end
    
    DevClient -->|Direct :6443| DevAPI
    DevAPI -.->|join token| DevW1
    DevAPI -.->|join token| DevW2
    DevAPI -.->|join token| DevW3
    DevCNI -.->|VXLAN| DevWorkers
    DevCNI -.->|VXLAN| DevCP
```

### Production
```mermaid
%%{init: {'flowchart': {'curve': 'linear'}}}%%
graph LR
    Client["kubectl Client<br/>~/.kube/config-k8s-prod"]
    VIP["VIP 10.20.0.20<br/>Keepalived VRRP v51"]
    CNI["Calico CNI VXLAN<br/>Pod CIDR 10.244.0.0/16<br/>Service CIDR 10.96.0.0/12"]
    
    subgraph CP1["CP1: devvm1-ha\n10.20.0.21"]
        HAP1["HAProxy :64430"]
        KP1["Keepalived VRRP"]
        API1["kube-apiserver :6443"]
        ETCD1["etcd"]
    end
    
    subgraph CP2["CP2: devvm2-ha\n10.20.0.22"]
        HAP2["HAProxy :64430"]
        KP2["Keepalived VRRP"]
        API2["kube-apiserver :6443"]
        ETCD2["etcd"]
    end
    
    subgraph CP3["CP3: devvm3-ha\n10.20.0.23"]
        HAP3["HAProxy :64430"]
        KP3["Keepalived VRRP"]
        API3["kube-apiserver :6443"]
        ETCD3["etcd"]
    end
    
    subgraph Workers["Worker Nodes (1+)"]
        W1["devvm4-ha<br/>10.20.0.24\nkubelet, kube-proxy, containerd"]
    end
    
    CNI["Calico CNI VXLAN<br/>Pod CIDR 10.244.0.0/16<br/>Service CIDR 10.96.0.0/12"]
    
    Client -->|VIP 10.20.0.20:64430| VIP
    VIP --> HAP1
    VIP -.-> HAP2
    VIP -.-> HAP3
    
    HAP1 -->|health check /healthz| API1
    HAP2 -.->|health check| API2
    HAP3 -.->|health check| API3
    
    KP1 -.->|VRRP track_script\nTCP :64430| HAP1
    KP2 -.->|VRRP track_script\nTCP :64430| HAP2
    KP3 -.->|VRRP track_script\nTCP :64430| HAP3
    
    VIP -.->|Workers join via VIP:64430| W1
    CNI -.->|VXLAN| Workers
    CNI -.->|VXLAN| CP1
    CNI -.->|VXLAN| CP2
    CNI -.->|VXLAN| CP3
```

> **For detailed architecture rationale, network design, and security model, see [docs/architecture.md](docs/architecture.md)**

---

## Prerequisites

- Ansible 2.12+ on control machine
- SSH access to all nodes as user with passwordless sudo (configured in inventory)
- Rocky Linux 9 / RHEL 9 / AlmaLinux 9 on target nodes
- Network connectivity between all nodes
- For production: VLAN/subnet supporting VRRP (Keepalived) and VIP

---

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

**Expected runtime:** 8-12 minutes

### 4. Verify Cluster Health

```bash
# Development
export KUBECONFIG=~/.kube/config-k8s-dev
kubectl get nodes -o wide
kubectl get pods -A -o wide
kubectl get componentstatuses

# Production
export KUBECONFIG=~/.kube/config-k8s-prod
kubectl get nodes -o wide
kubectl get pods -A -o wide
kubectl get componentstatuses
```

### 5. Deploy Production Cluster (HA)

```bash
# Deploy prod cluster (3 control planes with VIP, 1+ workers)
# Requires vault passwords - will prompt interactively
ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --ask-vault-pass
```

**Expected runtime:** 15-25 minutes

### 6. Verify Production HA

```bash
# Verify HAProxy stats via VIP
curl -u admin:your-password http://10.20.0.20:9000/stats

# Test API via VIP (HAProxy listens on 64430)
kubectl --server=https://10.20.0.20:64430 get nodes

# Verify VIP is bound on one control plane
ssh soa@devvm1-ha "ip addr show | grep 10.20.0.20"
```

---

## Re-run Safety

Playbooks are **fully idempotent** — safe to re-run anytime:
- Detects existing cluster state via `/etc/kubernetes/admin.conf`
- Generates fresh join tokens on-the-fly for new nodes
- Skips initialization if cluster already exists
- Only applies changes when configuration differs

---

## Project Structure

```
ansible-create-kubernetes-cluster/
├── ansible.cfg                 # Ansible configuration
├── deploy-cluster.yml          # Main entry point (same for dev & prod)
├── README.md                   # This file
├── docs/
│   ├── architecture.md         # Architecture deep dive
│   ├── runbook.md              # Operations runbook
│   └── scripts.md              # Utility scripts documentation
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

---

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
| `primary_interface` | `enp1s0` | Network interface for node IP |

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
control_plane_endpoint: "10.20.0.20:64430"
keepalived_vip: "10.20.0.20"
keepalived_interface: "enp1s0"
```

---

## Common Operations

> **For complete operational procedures, see [docs/runbook.md](docs/runbook.md)**

### Add Worker Node
```bash
# 1. Add to inventory (inventories/dev/hosts.ini or prod/hosts.ini)
# 2. Run playbook for new node only
ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --limit k8s-dev-w04
```

### Upgrade Kubernetes Patch Version
```bash
# 1. Update group_vars/all.yml: kubernetes_version
# 2. Run on control planes first (one at a time for prod!)
# 3. Then run on workers
```

### Backup etcd (Production)
```bash
ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /backup/etcd-snapshot-$(date +%F-%H%M).db
```

---

## Troubleshooting Quick Reference

| Issue | Check Command |
|-------|---------------|
| Node NotReady | `journalctl -u kubelet -f` |
| Pods Pending | `kubectl describe pod <pod> -n <ns>` |
| Join token expired | `kubeadm token create --print-join-command` |
| HAProxy down (prod) | `journalctl -u haproxy -f` |
| VIP not failing over | `journalctl -u keepalived -f` |
| Certs expiring | `kubeadm certs check-expiration` |

---

## Security Notes

### Production Hardening
- **Use Ansible Vault** for all passwords: `keepalived_auth_pass`, `haproxy_stats_password`
- **Rotate certificates** regularly: `kubeadm certs renew all`
- **Enable audit logging** (configured in kubeadm config)
- **Restrict API server access** via firewall rules
- **Use RBAC** for all cluster access
- **Enable Pod Security Standards** or Kyverno/OPA Gatekeeper

---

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

---

## License

MIT License — Feel free to use and modify for your infrastructure.

---

**Generated with patterns from the Redis Cluster Ansible project** — reusable VM provisioning, SSH, networking, and idempotency conventions.