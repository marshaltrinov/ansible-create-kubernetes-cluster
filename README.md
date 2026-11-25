# Ansible Kubernetes Cluster Deployment

Production-ready, idempotent Ansible project to deploy **Kubernetes v1.33** clusters using `kubeadm` and `containerd`. Supports both development (single control plane) and production (HA with 3 control planes + VIP) environments.

## Architecture

### Development Environment (`inventories/dev`)
- **Control Plane + etcd (1 node)**: Runs Kubernetes control plane components and stacked etcd
- **Worker Nodes (3 nodes)**: Runs workloads only
- **Load Balancing**: Direct connection to single control plane node IP (no VIP/HAProxy)

```mermaid
%%{init: {'flowchart': {'curve': 'linear'}}}%%
graph LR
    DevClient["kubectl Client<br/>~/.kube/config-k8s-dev"]
    DevCNI["Calico CNI VXLAN<br/>Pod CIDR 10.244.0.0/16<br/>Service CIDR 10.96.0.0/12"]
    
    subgraph DevCP
        DevCPInfo["CP Node: k8s-dev-cp01<br/>IP: 10.10.0.11"]
        DevAPI["kube-apiserver :6443"]
        DevETCD["etcd"]
        DevSCHED["kube-scheduler"]
        DevCM["kube-controller-manager"]
        DevKLET["kubelet"]
        DevCR["containerd"]
    end
    
    subgraph DevWorkers
        DevW1["k8s-dev-w01<br/>10.10.0.12<br/>kubelet, kube-proxy, containerd"]
        DevW2["k8s-dev-w02<br/>10.10.0.13<br/>kubelet, kube-proxy, containerd"]
        DevW3["k8s-dev-w03<br/>10.10.0.14<br/>kubelet, kube-proxy, containerd"]
    end
    
    DevClient -->|"Direct :6443"| DevAPI
    DevAPI -.->|"join token"| DevW1
    DevAPI -.->|"join token"| DevW2
    DevAPI -.->|"join token"| DevW3
    DevCNI -.->|"VXLAN"| DevW1
    DevCNI -.->|"VXLAN"| DevW2
    DevCNI -.->|"VXLAN"| DevW3
    DevCNI -.->|"VXLAN"| DevAPI
    DevCNI -.->|"VXLAN"| DevETCD

    classDef net fill:#e8f1ff,stroke:#2b6cb0,stroke-width:2px,color:#1a365d
    classDef cp fill:#edf7ed,stroke:#2f855a,stroke-width:2px,color:#1c4532
    classDef wk fill:#fffaf0,stroke:#c05621,stroke-width:2px,color:#5c2b0c

    class DevClient,DevCNI net
    class DevCPInfo,DevAPI,DevETCD,DevSCHED,DevCM,DevKLET,DevCR cp
    class DevW1,DevW2,DevW3 wk
```

### Production Environment (`inventories/prod`)
- **Control Plane + etcd + HAProxy + Keepalived (3 nodes)**: Stacked HA topology
  - Each node runs: Kubernetes Control Plane (`kube-apiserver`, `kube-controller-manager`, `kube-scheduler`) + stacked `etcd`
  - **HAProxy**: Load balances TCP traffic on port 6443 across all 3 API servers
  - **Keepalived**: Manages Virtual IP (VIP) for `controlPlaneEndpoint` — no single point of failure
- **Worker Nodes (1+ nodes)**: Runs workloads (control plane taints remain active on masters)

```mermaid
%%{init: {'flowchart': {'curve': 'linear'}}}%%
graph LR
    Client["kubectl Client<br/>~/.kube/config-k8s-prod"]
    VIP["VIP 10.10.0.20<br/>Keepalived VRRP v51"]
    CNI["Calico CNI VXLAN<br/>Pod CIDR 10.244.0.0/16<br/>Service CIDR 10.96.0.0/12"]
    
    subgraph CP1
        CP1Info["CP1: k8s-prod-cp01<br/>10.10.0.21"]
        HAP1["HAProxy :6443"]
        KP1["Keepalived VRRP"]
        API1["kube-apiserver :6443"]
        ETCD1["etcd"]
    end
    
    subgraph CP2
        CP2Info["CP2: k8s-prod-cp02<br/>10.10.0.22"]
        HAP2["HAProxy :6443"]
        KP2["Keepalived VRRP"]
        API2["kube-apiserver :6443"]
        ETCD2["etcd"]
    end
    
    subgraph CP3
        CP3Info["CP3: k8s-prod-cp03<br/>10.10.0.23"]
        HAP3["HAProxy :6443"]
        KP3["Keepalived VRRP"]
        API3["kube-apiserver :6443"]
        ETCD3["etcd"]
    end
    
    subgraph Workers
        W1["k8s-prod-w01<br/>10.10.0.24<br/>kubelet, kube-proxy, containerd"]
    end
    
    Client -->|"VIP 10.10.0.20:6443"| VIP
    VIP --> HAP1
    VIP -.-> HAP2
    VIP -.-> HAP3
    
    HAP1 -->|"health check /healthz"| API1
    HAP2 -.->|"health check"| API2
    HAP3 -.->|"health check"| API3
    
    KP1 -.->|"VRRP track_script TCP :6443"| HAP1
    KP2 -.->|"VRRP track_script TCP :6443"| HAP2
    KP3 -.->|"VRRP track_script TCP :6443"| HAP3
    
    VIP -.->|"Workers join via VIP"| W1
    CNI -.->|"VXLAN"| W1
    CNI -.->|"VXLAN"| API1
    CNI -.->|"VXLAN"| API2
    CNI -.->|"VXLAN"| API3

    classDef net fill:#e8f1ff,stroke:#2b6cb0,stroke-width:2px,color:#1a365d
    classDef cp fill:#edf7ed,stroke:#2f855a,stroke-width:2px,color:#1c4532
    classDef wk fill:#fffaf0,stroke:#c05621,stroke-width:2px,color:#5c2b0c

    class Client,VIP,CNI net
    class CP1Info,HAP1,KP1,API1,ETCD1,CP2Info,HAP2,KP2,API2,ETCD2,CP3Info,HAP3,KP3,API3,ETCD3 cp
    class W1 wk
```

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
├── deploy-cluster.yml          # Main entry point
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
    │   ├── tasks/
    │   │   ├── hostname.yml          # Set system hostname
    │   │   ├── network_interface.yml # Assign node IP to interface
    │   │   ├── firewall.yml          # Open Kubernetes ports
    │   │   ├── swap_disable.yml      # Disable swap permanently
    │   │   ├── kernel_modules.yml    # Load overlay, br_netfilter
    │   │   ├── sysctl.yml            # Apply Kubernetes sysctl
    │   │   ├── packages.yml          # Install base packages
    │   │   ├── time_sync.yml         # Configure chrony
    │   │   ├── etc_hosts.yml         # Update /etc/hosts
    │   │   └── verification.yml      # Verify OS baseline
    │   └── handlers/main.yml
    ├── containerd/             # Container runtime (all nodes)
    │   ├── tasks/
    │   │   ├── install.yml           # Add Docker repo, install containerd.io
    │   │   ├── config.yml            # Generate config.toml (SystemdCgroup)
    │   │   └── verification.yml      # Verify CRI, SystemdCgroup
    │   └── templates/config.toml.j2
    ├── ha_lb/                  # HAProxy + Keepalived (prod CP only)
    │   ├── tasks/
    │   │   ├── haproxy_install.yml   # Install HAProxy
    │   │   ├── haproxy_config.yml    # TCP 6443 LB with health checks
    │   │   ├── keepalived_install.yml# Install Keepalived
    │   │   ├── keepalived_config.yml # VRRP VIP + track HAProxy
    │   │   └── verification.yml      # Verify VIP, HAProxy stats
    │   └── templates/
    │       ├── haproxy.cfg.j2
    │       └── keepalived.conf.j2
    ├── kubernetes/             # kubeadm, kubelet, kubectl (all nodes)
    │   ├── tasks/
    │   │   ├── repo_setup.yml        # Add pkgs.k8s.io repo, import GPG key
    │   │   ├── install.yml           # Install pinned kubeadm/kubelet/kubectl
    │   │   ├── kubelet_config.yml    # systemd drop-in + config.yaml
    │   │   └── verification.yml      # Verify versions, configs
    │   └── templates/kubelet-config.yaml.j2
    ├── k8s_init/               # Initialize first control plane + CNI
    │   ├── tasks/
    │   │   ├── init_first_master.yml # kubeadm init with certSANs
    │   │   ├── fetch_kubeconfig.yml  # Copy admin.conf to control machine
    │   │   ├── install_cni.yml       # Calico operator + custom resources
    │   │   ├── generate_join_tokens.yml # Fresh tokens for CP/workers
    │   │   └── verification.yml      # Nodes Ready, pods Running
    │   └── templates/
    │       ├── kubeadm-config.yaml.j2
    │       └── calico-custom-resources.yaml.j2
    └── k8s_join/               # Join control planes and workers
        ├── tasks/
        │   ├── join_control_planes.yml # Join with --control-plane --certificate-key
        │   ├── join_workers.yml        # Standard worker join
        │   └── verification.yml        # Node Ready status
        └── templates/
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
control_plane_endpoint: "10.10.0.20:6443"
keepalived_vip: "10.10.0.20"
keepalived_interface: "eth0"
```

## Inventory Format

### Development (`inventories/dev/hosts.ini`)
```ini
[control_plane]
k8s-dev-cp01 ansible_host=192.168.122.210 node_ip=10.10.0.11

[workers]
k8s-dev-w01 ansible_host=192.168.122.137 node_ip=10.10.0.12
k8s-dev-w02 ansible_host=192.168.122.174 node_ip=10.10.0.13
k8s-dev-w03 ansible_host=192.168.122.167 node_ip=10.10.0.14

[k8s_cluster:children]
control_plane
workers

[k8s_cluster:vars]
ansible_user=soa
ansible_become=true
ansible_become_method=sudo
ansible_become_user=root
ha_enabled=false
cluster_name=k8s-dev
pod_network_cidr=10.244.0.0/16
service_cidr=10.96.0.0/12
control_plane_endpoint="10.10.0.11:6443"
```

### Production (`inventories/prod/hosts.ini`)
```ini
[control_plane]
k8s-prod-cp01 ansible_host=192.168.122.210 node_ip=10.10.0.21 vip_ip=10.10.0.20
k8s-prod-cp02 ansible_host=192.168.122.137 node_ip=10.10.0.22 vip_ip=10.10.0.20
k8s-prod-cp03 ansible_host=192.168.122.174 node_ip=10.10.0.23 vip_ip=10.10.0.20

[workers]
k8s-prod-w01 ansible_host=192.168.122.167 node_ip=10.10.0.24

[k8s_cluster:children]
control_plane
workers

[k8s_cluster:vars]
ansible_user=soa
ansible_become=true
ansible_become_method=sudo
ansible_become_user=root
ha_enabled=true
cluster_name=k8s-prod
pod_network_cidr=10.244.0.0/16
service_cidr=10.96.0.0/12
control_plane_endpoint="10.10.0.20:6443"
keepalived_vip=10.10.0.20
keepalived_interface=eth0
keepalived_virtual_router_id=51
```

## Execution Flow

```
deploy-cluster.yml Execution Order:
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

PLAY 1: common role (ALL nodes) — OS Baseline Preparation
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
This play prepares the operating system to meet Kubernetes prerequisites.

  1. Set hostname to match inventory_hostname
     WHY: Kubernetes identifies nodes by hostname; mismatch causes CSR/join failures.
  
  2. Assign node IP to primary interface (e.g., enp1s0)
     WHY: Kubernetes control plane uses node_ip for API server certSANs and pod networking.
        The IP must be on the interface before kubeadm init.
  
  3. Configure firewalld — Open all Kubernetes ports
     WHY: Default firewall blocks inter-node communication.
     Ports: 6443 (API), 10250/10255 (Kubelet), 2379/2380 (etcd), 179/4789/5473 (Calico),
            30000-32767 (NodePort). Immediate reload ensures rules apply.
  
  4. Disable swap permanently (swapoff -a + /etc/fstab)
     WHY: kubelet refuses to start if swap is enabled (memory pressure eviction logic).
  
  5. Load kernel modules: overlay, br_netfilter
     WHY: Required for container runtime (overlay) and pod networking (br_netfilter).
        Persisted via /etc/modules-load.d/kubernetes.conf.
  
  6. Apply sysctl parameters (bridge-nf-call-iptables, ip_forward, etc.)
     WHY: Enables bridged traffic to iptables (CNI) and IP forwarding (pod-to-pod).
        Persisted via /etc/sysctl.d/99-kubernetes.conf.
  
  7. Install base packages: chrony, iproute-tc, iptables, ipvsadm, socat, conntrack-tools, cri-tools
     WHY: chrony for time sync (critical for TLS certs); ipvsadm/conntrack for kube-proxy IPVS mode;
          cri-tools for CRI debugging; iproute-tc for traffic control (CNI).
  
  8. Configure chrony with Google NTP
     WHY: All nodes must have synchronized clocks (certificate validation, leader election).
  
  9. Update /etc/hosts with all cluster node IPs
     WHY: DNS may not exist; nodes must resolve each other by hostname during join.
  
  10. Verification: swap disabled, modules loaded, sysctl applied, time synced
     WHY: Fail fast before proceeding to container runtime install.

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

PLAY 2: containerd role (ALL nodes) — Container Runtime
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Installs and configures containerd as the CRI-compatible runtime.

  1. Detect distro (CentOS/RHEL/Rocky/AlmaLinux) and add Docker CE repo dynamically
     WHY: Official containerd.io packages are in Docker repo; URL varies by distro version.
  
  2. Install containerd.io (1.7.x series for K8s 1.33 compatibility)
     WHY: 2.x series has breaking changes; 1.7.x is tested with K8s 1.33.
  
  3. Generate /etc/containerd/config.toml with SystemdCgroup=true
     WHY: Kubernetes requires systemd cgroup driver for proper resource accounting.
  
  4. Set sandbox_image to registry.k8s.io/pause:3.10 (matches K8s 1.33)
     WHY: Pause image version must match Kubernetes version.
  
  5. Enable/start containerd service
     WHY: kubelet connects to containerd via CRI socket.
  
  6. Verification: service active, crictl info shows containerd, SystemdCgroup enabled
     WHY: Ensure runtime is ready before kubelet starts.

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

PLAY 3: kubernetes role (ALL nodes) — kubeadm, kubelet, kubectl
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Installs Kubernetes binaries from official pkgs.k8s.io repository.

  1. Import Kubernetes GPG key via rpm_key module
     WHY: pkgs.k8s.io uses new GPG key; rpm_key pre-imports to avoid makecache failure.
  
  2. Add kubernetes.repo with repo_gpgcheck=0
     WHY: Disable repomd.xml signature check (was failing); gpgcheck=1 still verifies packages.
  
  3. Install pinned versions: kubeadm-1.33.1, kubelet-1.33.1, kubectl-1.33.1
     WHY: Version pinning prevents accidental upgrades; exclude in repo config holds packages.
  
  4. Configure kubelet systemd drop-in: --cgroup-driver=systemd, --max-pods=110
     WHY: Must match containerd SystemdCgroup; drop-in persists across upgrades.
  
  4. Generate /var/lib/kubelet/config.yaml with cgroupDriver: systemd
     WHY: Kubelet reads config file on startup; declarative configuration.
  
  5. Verification: binary versions, drop-in exists, config exists
     WHY: Confirm all components installed correctly before cluster init.

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

PLAY 4: ha_lb role (CONTROL PLANE only, when ha_enabled=true) — HA Layer
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Deploys HAProxy + Keepalived for control plane high availability (production only).

  1. Install HAProxy, configure TCP load balancing on :6443
     Backends = all control plane node_ip:6443
     Health check: HTTP GET /healthz (expect 200)
     WHY: Distributes API traffic; health check removes failed CPs automatically.
  
  2. Install Keepalived, configure VRRP with VIP
     Master priority = base + 10; Backup priority = base
     Track script: TCP connect to localhost:6443 (HAProxy)
     WHY: VIP fails over when HAProxy dies; track_script ensures VIP follows healthy HAProxy.
  
  3. Verification: VIP bound on one CP, HAProxy stats accessible, API health check passes
     WHY: Ensure HA layer works before cluster init (kubeadm needs reachable endpoint).

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

PLAY 5: k8s_init role (CONTROL PLANE[0] only, when not initialized) — Cluster Bootstrap
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Initializes the first control plane and installs CNI.

  1. Check /etc/kubernetes/admin.conf exists → skip if initialized
     WHY: Idempotency — re-running playbook won't re-initialize existing cluster.
  
  2. Compute certSANs list: controlPlaneEndpoint IP + 127.0.0.1 + other CP IPs
     WHY: API server cert must include all IPs clients use to connect (VIP, node IPs, localhost).
  
  3. Generate kubeadm config with controlPlaneEndpoint, podNetworkCidr, serviceCidr
     WHY: Declarative init config; avoids CLI flags; enables --upload-certs for HA.
  
  4. Run `kubeadm init --config=... --upload-certs`
     WHY: Bootstraps etcd, API server, controller-manager, scheduler; uploads certs for HA joins.
  
  5. Copy admin.conf to ~/.kube/config (root) and fetch to control machine
     WHY: Enables immediate kubectl access from control machine.
  
  6. Install Calico CNI: Tigera operator + custom resources (Installation, APIServer, FelixConfiguration)
     IPPool CIDR = pod_network_cidr; VXLAN encapsulation; nodeAddressAutodetection = primary_interface
     WHY: Calico provides pod networking + network policy; operator manages lifecycle.
  
  7. Wait for Calico pods (calico-system, calico-apiserver) to be Ready
     WHY: CNI must be functional before workload pods can be scheduled.
  
  8. Generate join tokens: `kubeadm token create --print-join-command`
     Control plane token includes --certificate-key from `kubeadm init phase upload-certs`
     Worker token is standard
     CA cert hash generated via openssl
     WHY: Tokens expire (24h default); generate fresh on each run for new nodes.
  
  9. Verification: nodes Ready, all pods Running, componentstatuses Healthy
     WHY: Confirm cluster is healthy before joining additional nodes.

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

PLAY 6: k8s_join role (CONTROL PLANE[1:] + WORKERS) — Scale Cluster
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Joins remaining nodes to the cluster.

  1. For additional control planes: check if already joined → run join with --control-plane --certificate-key
     WHY: Stacked HA — each CP runs etcd + control plane components; --certificate-key decrypts uploaded certs.
  
  2. For workers: check if already joined → run standard join command
     WHY: Workers only run kubelet + kube-proxy + container runtime.
  
  3. Verification: node appears in `kubectl get nodes` with Ready status
     WHY: Confirm successful join before playbook completes.

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

RE-RUN SAFETY (Idempotency)
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
- /etc/kubernetes/admin.conf check → skips init if cluster exists
- Fresh join tokens generated each run (expired tokens won't block)
- create || replace pattern for Calico resources (idempotent)
- Firewall rules use firewalld module (idempotent)
- Template-based configs with backup: true (only changes on diff)
- Handlers with flush_handlers for ordered service restarts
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