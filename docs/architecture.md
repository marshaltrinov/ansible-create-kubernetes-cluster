# Architecture Deep Dive

This document explains the architectural decisions, design principles, and detailed differences between development and production environments.

---

## Design Principles

| Principle | Implementation |
|-----------|----------------|
| **Idempotency** | All playbooks safe to re-run; state checks before actions |
| **Immutable Infrastructure** | Nodes provisioned from baseline; pets → cattle via Ansible |
| **Version Pinning** | Exact versions for K8s, containerd, Calico in `group_vars/all.yml` |
| **Separation of Concerns** | Roles: common, containerd, kubernetes, ha_lb, k8s_init, k8s_join |
| **Environment Parity** | Same playbook, different inventory/variables for dev/prod |
| **Security by Default** | SELinux permissive (required), firewalld managed, Vault for prod secrets |
| **HA First (Prod)** | No single point of failure in production |

---

## Dev vs Prod Architecture Comparison

### High-Level Topology

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                        DEVELOPMENT ENVIRONMENT                              │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │                    CONTROL PLANE (k8s-dev-cp01)                     │   │
│   │  10.10.0.11                                                          │   │
│   │  ┌─────────┐ ┌─────┐ ┌────────────┐ ┌────────────────┐ ┌────────┐  │   │
│   │  │API:6443 │ │etcd │ │ Scheduler  │ │Controller Mgr  │ │Kubelet │  │   │
│   │  └─────────┘ └─────┘ └────────────┘ └────────────────┘ └────────┘  │   │
│   │  ┌──────────────────────────────────────────────────────────────┐   │   │
│   │  │                    containerd (CRI)                           │   │   │
│   │  └──────────────────────────────────────────────────────────────┘   │   │
│   │  ┌──────────────────────────────────────────────────────────────┐   │   │
│   │  │              Calico CNI (VXLAN, 10.244.0.0/16)               │   │   │
│   │  └──────────────────────────────────────────────────────────────┘   │   │
│   └─────────────────────────────────────────────────────────────────────┘   │
│                                    │                                        │
│                                    │ Direct :6443                            │
│                                    ▼                                        │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │                        WORKERS (3x)                                 │   │
│   │  k8s-dev-w01:10.10.0.12  │  k8s-dev-w02:10.10.0.13  │  k8s-dev-w03│   │
│   │  ┌────────┐ ┌────────┐   │  ┌────────┐ ┌────────┐   │  ┌────────┐  │   │
│   │  │Kubelet │ │container│   │  │Kubelet │ │container│   │  │Kubelet │  │   │
│   │  │Proxy   │ │d       │   │  │Proxy   │ │d       │   │  │Proxy   │  │   │
│   │  └────────┘ └────────┘   │  └────────┘ └────────┘   │  └────────┘  │   │
│   └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────────────┐
│                        PRODUCTION ENVIRONMENT                               │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │                      VIP: 10.20.0.20 (Keepalived)                   │   │
│   │                              │                                      │   │
│   │                    ┌─────────┴─────────┐                            │   │
│   │                    ▼                   ▼                            │   │
│   │              ┌─────────┐          ┌─────────┐                      │   │
│   │              │ HAProxy │◄────────►│ HAProxy │  (all 3 CPs)         │   │
│   │              │  :64430 │  health  │  :64430 │                      │   │
│   │              └────┬────┘  check    └────┬────┘                      │   │
│   │                   │                     │                            │   │
│   └───────────────────┼─────────────────────┼────────────────────────────┘   │
│                       │                     │                                │
│         ┌─────────────┼─────────────┐       │                                │
│         ▼             ▼             ▼       ▼                                │
│   ┌─────────┐   ┌─────────┐   ┌─────────┐                                   │
│   │  CP1    │   │  CP2    │   │  CP3    │   Stacked HA Topology             │
│   │10.20.0.21│   │10.20.0.22│   │10.20.0.23│   (etcd + CP on same nodes)   │
│   └────┬────┘   └────┬────┘   └────┬────┘                                   │
│        │             │             │                                        │
│   ┌────┴────┐   ┌────┴────┐   ┌────┴────┐                                   │
│   │API:6443 │   │API:6443 │   │API:6443 │                                   │
│   │  etcd   │   │  etcd   │   │  etcd   │                                   │
│   └─────────┘   └─────────┘   └─────────┘                                   │
│                                                                             │
│                                    │                                        │
│                                    │ VIP:64430                               │
│                                    ▼                                        │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │                        WORKERS (1+)                                 │   │
│   │  devvm4-ha:10.20.0.24  │  devvm5-ha:10.20.0.25  │  ...            │   │
│   └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Detailed Comparison Table

| Aspect | Development | Production | Rationale |
|--------|-------------|------------|-----------|
| **Control Planes** | 1 | 3 | Prod requires HA; dev simplicity |
| **etcd Topology** | Stacked (on CP) | Stacked (on each CP) | Simpler ops, same pattern |
| **API Endpoint** | Direct node IP:6443 | VIP:64430 (HAProxy) | Prod: no SPOF, load distribution |
| **Load Balancer** | None | HAProxy (TCP L4) | Prod: distribute API traffic |
| **VIP Management** | None | Keepalived VRRP | Prod: automatic failover |
| **HAProxy Port** | N/A | 64430 (not 6443) | Avoids conflict with local API server |
| **API Server Port** | 6443 | 6443 (each CP) | Standard K8s port |
| **Worker Join** | Direct to CP | Via VIP:64430 | Prod: workers survive CP failure |
| **Secrets** | Plain text | Ansible Vault | Prod: security compliance |
| **Cert SANs** | CP IP + 127.0.0.1 | VIP + all CP IPs + 127.0.0.1 | Clients connect via various IPs |
| **Kubelet Max Pods** | 110 | 250 (recommended) | Prod: higher density |
| **Resource Limits** | Default | Tuned for workload | Prod: production sizing |

---

## Network Design

### IP Addressing Scheme

```
Development (10.10.0.0/24):
├── 10.10.0.11  → k8s-dev-cp01 (Control Plane)
├── 10.10.0.12  → k8s-dev-w01  (Worker)
├── 10.10.0.13  → k8s-dev-w02  (Worker)
└── 10.10.0.14  → k8s-dev-w03  (Worker)

Production (10.20.0.0/24):
├── 10.20.0.20  → VIP (Keepalived)
├── 10.20.0.21  → devvm1-ha (CP1)
├── 10.20.0.22  → devvm2-ha (CP2)
├── 10.20.0.23  → devvm3-ha (CP3)
├── 10.20.0.24  → devvm4-ha (Worker 1)
└── 10.20.0.25+ → Additional workers
```

### Kubernetes Network CIDRs

| CIDR | Purpose | Value | Notes |
|------|---------|-------|-------|
| **Pod Network** | Pod-to-pod communication | `10.244.0.0/16` | Calico VXLAN overlay |
| **Service Network** | ClusterIP services | `10.96.0.0/12` | Internal load balancing |
| **Node Network** | Node-to-node (underlay) | `10.10.0.0/24` / `10.20.0.0/24` | Physical/VLAN IPs |

### Calico CNI Configuration

```yaml
# Key settings in calico-custom-resources.yaml.j2
encapsulation: VXLAN                    # Overlay mode (works across subnets)
ipPool:
  cidr: 10.244.0.0/16                   # Matches pod_network_cidr
  natOutgoing: true                     # SNAT for external traffic
nodeAddressAutodetection:
  interface: enp1s0                     # Primary interface for node IP
```

**Why VXLAN?**
- Works across L3 boundaries (no L2 adjacency required)
- Compatible with cloud, on-prem, VM environments
- VXLAN overhead: ~50 bytes/packet (acceptable for most workloads)

### HAProxy Configuration (Production)

```haproxy
frontend kubernetes-api
    bind *:64430                         # Listen on 64430 (not 6443!)
    mode tcp
    default_backend kubernetes-api

backend kubernetes-api
    mode tcp
    balance roundrobin
    option tcp-check
    # Health check: HTTP GET /healthz on each API server
    server cp1 10.20.0.21:6443 check fall 3 rise 2 inter 2000
    server cp2 10.20.0.22:6443 check fall 3 rise 2 inter 2000
    server cp3 10.20.0.23:6443 check fall 3 rise 2 inter 2000
```

**Why Port 64430?**
- Kubernetes API server binds to 6443 on each control plane
- HAProxy cannot bind to 6443 on the same interface as the API server
- 64430 avoids conflict while remaining in registered port range

### Keepalived VRRP Configuration

```vrrp
vrrp_instance VI_1 {
    state MASTER/BACKUP                  # Determined by priority
    interface enp1s0                     # Physical interface
    virtual_router_id 51                 # Unique per cluster (0-255)
    priority 110/100/100                 # Master gets +10
    advert_int 1                         # Hello interval (seconds)
    
    authentication {
        auth_type PASS
        auth_pass <vault-encrypted>
    }
    
    track_script {
        chk_haproxy                      # Custom script checking :64430
    }
    
    virtual_ipaddress {
        10.20.0.20/24 dev enp1s0         # VIP
    }
}
```

**Failover Behavior:**
1. Master sends VRRP advertisements every 1 second
2. If 3 advertisements missed (3 seconds), backup promotes to master
3. `track_script` checks HAProxy health every 2 seconds
4. If HAProxy unhealthy, priority drops, triggering failover
5. VIP moves to new master within ~3-5 seconds

---

## Component Version Matrix

| Component | Version | Source | Notes |
|-----------|---------|--------|-------|
| **Kubernetes** | 1.33.1 | pkgs.k8s.io | Pinned patch version |
| **kubeadm** | 1.33.1 | pkgs.k8s.io | Matches K8s version |
| **kubelet** | 1.33.1 | pkgs.k8s.io | Matches K8s version |
| **kubectl** | 1.33.1 | pkgs.k8s.io | Matches K8s version |
| **containerd** | 1.7.13 | Docker CE repo | 1.7.x series for K8s 1.33 |
| **Calico** | v3.27.3 | GitHub manifests | CNI + NetworkPolicy |
| **HAProxy** | 2.8.x | DNF (Rocky 9) | L4 TCP load balancer |
| **Keepalived** | 2.2.x | DNF (Rocky 9) | VRRP VIP management |
| **Chrony** | 4.x | DNF (Rocky 9) | NTP time sync |
| **CRI Tools** | 1.33.x | DNF (Rocky 9) | `crictl` for debugging |

### Version Compatibility Rules

- **Kubernetes ↔ containerd**: 1.33.x requires containerd 1.7.x (2.x has breaking changes)
- **Kubernetes ↔ Calico**: Calico v3.27+ supports K8s 1.33
- **Kubernetes ↔ Pause Image**: 1.33.1 requires `registry.k8s.io/pause:3.10`
- **kubeadm ↔ kubelet ↔ kubectl**: Must match exactly (enforced by version pinning)

---

## Security Model

### Network Segmentation

```
┌─────────────────────────────────────────────────────────────────┐
│                      TRUST BOUNDARIES                           │
├─────────────────────────────────────────────────────────────────┤
│                                                                 │
│  INTERNET ──────► [Firewall] ──────► [VIP:64430] ──────► CPs   │
│                       │                    │                    │
│                       │                    ▼                    │
│                       │             [HAProxy:64430]             │
│                       │                    │                    │
│                       │         ┌──────────┼──────────┐        │
│                       │         ▼          ▼          ▼        │
│                       │      [CP1:6443] [CP2:6443] [CP3:6443]   │
│                       │         │          │          │        │
│                       │         └──────────┼──────────┘        │
│                       │                    │                    │
│                       │                    ▼                    │
│                       │             [etcd:2379/2380]            │
│                       │                    │                    │
│                       │         ┌──────────┼──────────┐        │
│                       │         ▼          ▼          ▼        │
│                       │      [Worker]    [Worker]   [Worker]    │
│                       │       :10250     :10250     :10250      │
│                       │                    │                    │
│                       └────────────────────┼────────────────────┘
│                                            │
│                                    [Calico VXLAN:4789]           │
│                                            │
│                                    [BGP:179] (if enabled)        │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

### Firewall Rules (Managed by `common` role)

| Port | Protocol | Direction | Purpose | Nodes |
|------|----------|-----------|---------|-------|
| 6443 | TCP | Inbound | Kube API server | Control Planes |
| 64430 | TCP | Inbound | HAProxy API LB | Control Planes (Prod) |
| 2379-2380 | TCP | Inbound | etcd client/peer | Control Planes |
| 10250 | TCP | Inbound | Kubelet API | All |
| 10255 | TCP | Inbound | Kubelet read-only | All |
| 179 | TCP | Both | Calico BGP | All |
| 4789 | UDP | Both | Calico VXLAN | All |
| 5473 | TCP | Both | Calico Typha | All |
| 30000-32767 | TCP | Inbound | NodePort services | All |
| 9000 | TCP | Inbound | HAProxy stats | Control Planes (Prod) |

### Certificate Management

```yaml
# kubeadm-config.yaml.j2 generates certSANs:
certSANs:
  - "10.20.0.20"      # VIP (prod) / CP IP (dev)
  - "127.0.0.1"       # Localhost
  - "10.20.0.21"      # CP1 node IP
  - "10.20.0.22"      # CP2 node IP
  - "10.20.0.23"      # CP3 node IP
  - "k8s-prod"        # Cluster name (DNS)
  - "kubernetes"      # Default service DNS
  - "kubernetes.default"
  - "kubernetes.default.svc"
  - "kubernetes.default.svc.cluster.local"
```

**Certificate Rotation:**
- CA cert: 10 years (kubeadm default)
- Server/client certs: 1 year
- Renewal: `kubeadm certs renew all` (run before expiry)
- Automation: Schedule quarterly via cron/systemd timer

### RBAC Model

```
Cluster Roles (Global):
├── cluster-admin          → Full access (break-glass only)
├── admin                  → Namespace-scoped admin
├── view                   → Read-only across namespaces
└── edit                   → Read/write in namespace

Custom Roles (Application):
├── app-deployer           → Deploy/update apps in namespace
├── app-operator           → Manage CRDs in namespace
└── monitoring-view        → Prometheus/Grafana read access

Binding Strategy:
├── Dev: cluster-admin for team (simplicity)
├── Prod: Namespace-scoped roles + least privilege
└── CI/CD: Dedicated service accounts with minimal roles
```

---

## Execution Flow & Idempotency

### Playbook Execution Order

```
deploy-cluster.yml
├── PLAY 1: common role (ALL nodes)
│   ├── SELinux permissive
│   ├── Hostname → inventory_hostname
│   ├── Network interface IP assignment
│   ├── Firewalld: open K8s ports
│   ├── Swap disable (permanent)
│   ├── Kernel modules: overlay, br_netfilter
│   ├── Sysctl: bridge-nf-call-iptables, ip_forward
│   ├── Packages: chrony, ipvsadm, conntrack, cri-tools
│   ├── Chrony: Google NTP
│   ├── /etc/hosts: all cluster nodes
│   └── Verification
│
├── PLAY 2: containerd role (ALL nodes)
│   ├── Docker CE repo (per distro)
│   ├── Install containerd.io 1.7.13
│   ├── Config: SystemdCgroup=true, pause:3.10
│   ├── Enable/start containerd
│   └── Verification: crictl, SystemdCgroup
│
├── PLAY 3: kubernetes role (ALL nodes)
│   ├── K8s GPG key import
│   ├── kubernetes.repo (v1.33 stable)
│   ├── Install pinned: kubeadm/kubelet/kubectl 1.33.1
│   ├── Kubelet drop-in: --cgroup-driver=systemd
│   ├── /var/lib/kubelet/config.yaml: cgroupDriver=systemd
│   └── Verification
│
├── PLAY 4: ha_lb role (CONTROL PLANES, ha_enabled=true)
│   ├── Install HAProxy + SELinux config
│   ├── Config: TCP 64430 → CP IPs:6443 (health check /healthz)
│   ├── Install Keepalived + VRRP config
│   ├── Track script: HAProxy health → VIP failover
│   └── Verification: VIP bound, stats accessible
│
├── PLAY 5: k8s_init role (CONTROL_PLANE[0], not initialized)
│   ├── Check /etc/kubernetes/admin.conf → skip if exists
│   ├── certSANs: VIP + all CP IPs + localhost
│   ├── kubeadm init --config --upload-certs
│   ├── Fetch admin.conf → ~/.kube/config-k8s-{dev,prod}
│   ├── Install Calico: Tigera operator + custom resources
│   ├── Wait for Calico pods Ready
│   ├── Generate join tokens (CP + worker)
│   └── Verification: nodes Ready, pods Running
│
└── PLAY 6: k8s_join role (CONTROL_PLANE[1:] + WORKERS)
    ├── CP join: --control-plane --certificate-key
    ├── Worker join: standard token
    └── Verification: node Ready
```

### Idempotency Patterns Used

| Pattern | Usage | Example |
|---------|-------|---------|
| **Stat check + when** | Skip if already done | `/etc/kubernetes/admin.conf` exists → skip init |
| **Dynamic generation** | Fresh tokens each run | `kubeadm token create` via command module |
| **Template + backup** | Config only changes on diff | `template: backup=true` |
| **Handler flush** | Ordered restarts | `meta: flush_handlers` before verification |
| **Create/replace** | Idempotent resource apply | Calico CRDs: `kubectl apply` or `replace` |
| **Firewalld module** | Idempotent port management | `ansible.posix.firewalld` |

---

## Failure Scenarios & Mitigations

| Scenario | Detection | Mitigation | Recovery Time |
|----------|-----------|------------|---------------|
| **Single CP failure (prod)** | HAProxy health check fails | VIP fails over, traffic to healthy CPs | ~3-5 seconds |
| **Two CP failure (prod)** | etcd quorum lost | etcd disaster recovery from snapshot | 15-30 minutes |
| **Worker failure** | Node NotReady, pods evicted | Reschedule pods on healthy workers | ~1-2 minutes |
| **HAProxy failure** | Keepalived track_script fails | VIP moves to CP with healthy HAProxy | ~3-5 seconds |
| **VIP split brain** | Multiple CPs claim VIP | VRRP priority + track_script prevents | Automatic |
| **Certificate expiry** | `kubeadm certs check-expiration` | Quarterly renewal automation | N/A (preventive) |
| **etcd disk full** | Monitoring alerts | Quota + compaction + monitoring | Preventive |
| **Network partition** | VRRP/health checks fail | Quorum requires majority (2/3) | Automatic |

---

## Scaling Considerations

### Control Plane Scaling (Production)

| CP Count | etcd Quorum | Tolerates Failure | Use Case |
|----------|-------------|-------------------|----------|
| 1 | 1 | 0 | Dev only |
| 3 | 2 | 1 | Standard production |
| 5 | 3 | 2 | High availability critical |
| 7 | 4 | 3 | Extreme HA (rare) |

**Recommendation:** 3 control planes for most production workloads. 5 only if you need to survive 2 simultaneous failures.

### Worker Scaling

- **No theoretical limit** (tested to 100+)
- **Practical limits:**
  - kubelet `--max-pods=110` (default) → 250 for prod
  - API server QPS/burst limits
  - etcd performance (watchers, lease renewals)
  - CNI scalability (Calico: ~500 nodes per IP pool)

### Network Scaling

```yaml
# For larger clusters, consider:
pod_network_cidr: "10.0.0.0/8"      # Larger pod CIDR
service_cidr: "10.100.0.0/16"       # Larger service CIDR
# Calico: Multiple IPPools for different node groups
```

---

## Operational Philosophy

### Pets vs Cattle

- **Control Planes (Prod):** Pets with HA (individually important but replaceable)
- **Workers:** Cattle (fully disposable, replace via inventory + playbook)
- **Etcd:** Pet cluster (requires quorum, backup critical)

### Change Management

1. **Always test in dev first** — identical playbook, different inventory
2. **Use `--check --diff`** before applying
3. **One control plane at a time** for upgrades (prod)
4. **Maintain rollback plan** — etcd snapshots before major changes
5. **Document every change** — Git commits = change log

### Monitoring Essentials

| Metric | Alert Threshold | Tool |
|--------|-----------------|------|
| Node Ready | < 100% | kube-state-metrics |
| Pod Restart Rate | > 5/min | Prometheus |
| API Server Latency (p99) | > 1s | Prometheus |
| etcd DB Size | > 2GB | Prometheus |
| Certificate Expiry | < 30 days | Custom script |
| Disk Usage (root, /var/lib/kubelet) | > 80% | Node Exporter |
| HAProxy Backend Down | Any | HAProxy stats |

---

## Future Architecture Evolution

### Planned Enhancements

| Enhancement | Status | Effort |
|-------------|--------|--------|
| **Cilium CNI option** | Designed | Medium |
| **External load balancer (MetalLB/Cloud)** | Research | Medium |
| **GitOps (ArgoCD/Flux)** | Backlog | High |
| **Cluster API (CAPI) for node lifecycle** | Backlog | High |
| **Multi-cluster (Cluster Federation)** | Backlog | Very High |
| **Service Mesh (Istio/Linkerd)** | Backlog | High |
| **Policy Engine (Kyverno/OPA)** | Backlog | Medium |

### Migration Paths

- **Dev → Prod:** Same playbook, promote inventory, enable HA, add Vault
- **Single CP → HA:** Add 2 CPs to inventory, run playbook (auto-joins)
- **Calico → Cilium:** Swap CNI role, update manifests, rolling migration

---

## Related Documentation

- [Operations Runbook](runbook.md) - Day-to-day operational procedures
- [README](../README.md) - Quick start and overview
- [Utility Scripts](scripts.md) - Non-deployment scripts documentation
- [Ansible Roles](../roles/) - Implementation details

---

*Last updated: 2026-12-03*
*Architecture version: 1.0*