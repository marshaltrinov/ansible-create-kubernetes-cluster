# Kubernetes Cluster Operations Runbook

This runbook covers day-to-day operational procedures for both development and production Kubernetes clusters deployed with this Ansible project.

---

## Table of Contents

1. [Prerequisites](#prerequisites)
2. [Environment Overview](#environment-overview)
3. [Deployment Procedures](#deployment-procedures)
4. [Verification & Health Checks](#verification--health-checks)
5. [Scaling Operations](#scaling-operations)
6. [Upgrade Procedures](#upgrade-procedures)
7. [Backup & Restore](#backup--restore)
8. [Troubleshooting](#troubleshooting)
9. [Security Hardening](#security-hardening)
10. [Emergency Procedures](#emergency-procedures)

---

## Prerequisites

### Control Machine Requirements
- Ansible 2.12+
- SSH access to all nodes as user with passwordless sudo
- `kubectl` installed locally
- `ansible-vault` for production secrets

### Required Files
```bash
# Development
inventories/dev/hosts.ini          # Edit with your IPs
inventories/dev/group_vars/all.yml # Dev overrides (already configured)

# Production
inventories/prod/hosts.ini         # Edit with your IPs
inventories/prod/group_vars/all.yml# Prod overrides (already configured)
# Vault-encrypted passwords for production:
# - vault_keepalived_auth_pass
# - vault_haproxy_stats_password
```

---

## Environment Overview

| Aspect | Development | Production |
|--------|-------------|------------|
| **Control Planes** | 1 | 3 (stacked HA) |
| **Workers** | 3 | 1+ |
| **HA** | ❌ No | ✅ HAProxy + Keepalived |
| **API Endpoint** | Direct: `10.10.0.11:6443` | VIP: `10.20.0.20:64430` |
| **Load Balancer** | None | HAProxy (TCP 64430) |
| **VIP** | None | 10.20.0.20 (Keepalived VRRP) |
| **Secrets** | Plain text | Ansible Vault required |
| **Use Case** | Local testing, CI/CD | Production workloads |

---

## Deployment Procedures

### 1. Pre-deployment Validation (Always Run First)

```bash
# Syntax check
ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --syntax-check

# Lint check (requires ansible-lint)
ansible-lint deploy-cluster.yml

# Dry run (check mode) - shows what would change
ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --check --diff
```

### 2. Deploy Development Cluster

```bash
# Deploy dev cluster (single control plane, 3 workers)
ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml
```

**Expected runtime:** 8-12 minutes

### 3. Deploy Production Cluster

```bash
# Deploy prod cluster (3 control planes with VIP, 1+ workers)
# Requires vault passwords - will prompt interactively
ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --ask-vault-pass
```

**Expected runtime:** 15-25 minutes

### 4. Post-deployment Verification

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

# Verify HAProxy stats (prod only)
curl -u admin:your-password http://10.20.0.20:9000/stats

# Verify VIP is bound on one control plane (prod only)
ssh soa@devvm1-ha "ip addr show | grep 10.20.0.20"
```

---

## Verification & Health Checks

### Daily Health Checks

```bash
# 1. Node status
kubectl get nodes -o wide

# 2. System pods health
kubectl get pods -n kube-system -o wide

# 3. All pods health
kubectl get pods -A -o wide | grep -v Running | grep -v Completed

# 4. Component statuses
kubectl get componentstatuses

# 5. Resource usage
kubectl top nodes
kubectl top pods -A

# 6. etcd health (run on each control plane)
kubectl exec -n kube-system etcd-<node-name> -- etcdctl endpoint health --cluster

# 7. Certificate expiration check
kubeadm certs check-expiration
```

### Weekly Deep Checks

```bash
# 1. Full cluster audit
kubectl get all -A -o wide

# 2. Persistent volume status
kubectl get pv,pvc -A

# 3. Network policy verification
kubectl get networkpolicies -A

# 4. Check for failed/evicted pods
kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded

# 5. Audit logs review (if enabled)
# kubectl logs -n kube-system kube-apiserver-<node> | grep audit
```

### Production-Specific Checks

```bash
# 1. HAProxy backend health
curl -u admin:password http://10.20.0.20:9000/stats | grep -E "(UP|DOWN)"

# 2. Keepalived VIP status
ssh soa@devvm1-ha "ip addr show dev enp1s0 | grep 10.20.0.20"
ssh soa@devvm2-ha "ip addr show dev enp1s0 | grep 10.20.0.20"
ssh soa@devvm3-ha "ip addr show dev enp1s0 | grep 10.20.0.20"

# 3. VRRP state
ssh soa@devvm1-ha "cat /proc/net/vrrp"
```

---

## Scaling Operations

### Add Worker Node (Both Environments)

1. **Add to inventory:**
   ```ini
   # inventories/dev/hosts.ini or inventories/prod/hosts.ini
   [workers]
   k8s-dev-w04 ansible_host=192.168.122.200 node_ip=10.10.0.15
   # or for prod:
   devvm5-ha ansible_host=192.168.122.201 node_ip=10.20.0.25
   ```

2. **Run deployment (only affects new node):**
   ```bash
   ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --limit k8s-dev-w04
   # or for prod:
   ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --limit devvm5-ha --ask-vault-pass
   ```

3. **Verify:**
   ```bash
   kubectl get nodes -o wide
   ```

### Add Control Plane Node (Production Only)

> ⚠️ **Only for production** - Dev environment uses single control plane

1. **Add to inventory:**
   ```ini
   # inventories/prod/hosts.ini
   [control_plane]
   devvm1-ha ansible_host=192.168.122.252 node_ip=10.20.0.21 vip_ip=10.20.0.20
   devvm2-ha ansible_host=192.168.122.21 node_ip=10.20.0.22 vip_ip=10.20.0.20
   devvm3-ha ansible_host=192.168.122.40 node_ip=10.20.0.23 vip_ip=10.20.0.20
   devvm4-ha ansible_host=192.168.122.200 node_ip=10.20.0.25 vip_ip=10.20.0.20  # NEW
   ```

2. **Update Keepalived config** (increase virtual_router_id if needed, adjust priorities)

3. **Run deployment for new control plane only:**
   ```bash
   ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --limit devvm4-ha --ask-vault-pass
   ```

4. **Verify:**
   ```bash
   kubectl get nodes -o wide
   # Check HAProxy stats - new backend should appear
   curl -u admin:password http://10.20.0.20:9000/stats
   ```

### Remove Worker Node

```bash
# 1. Drain node
kubectl drain k8s-dev-w01 --ignore-daemonsets --delete-emptydir-data --force

# 2. Delete node from cluster
kubectl delete node k8s-dev-w01

# 3. Remove from inventory
# Edit inventories/dev/hosts.ini

# 4. (Optional) Clean up node - run on the node itself
# kubeadm reset -f
# rm -rf /etc/kubernetes /var/lib/kubelet /var/lib/etcd /etc/cni /opt/cni
```

### Remove Control Plane Node (Production Only)

> ⚠️ **Critical:** Ensure at least 2 control planes remain for quorum

```bash
# 1. Drain node
kubectl drain devvm3-ha --ignore-daemonsets --delete-emptydir-data --force

# 2. Delete node from cluster
kubectl delete node devvm3-ha

# 3. Remove etcd member (run on surviving control plane)
kubectl exec -n kube-system etcd-devvm1-ha -- etcdctl member remove <member-id-of-devvm3-ha>

# 4. Remove from inventory
# Edit inventories/prod/hosts.ini

# 5. Update HAProxy config (remove backend server line)
# Run playbook to regenerate HAProxy config
ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --tags haproxy_config --ask-vault-pass
```

---

## Upgrade Procedures

### Upgrade Kubernetes Patch Version (e.g., 1.33.1 → 1.33.2)

1. **Update version in group_vars/all.yml:**
   ```yaml
   kubernetes_version: "1.33.2"
   # kubernetes_version_major_minor stays "1.33"
   ```

2. **Update containerd if needed** (check compatibility matrix):
   ```yaml
   containerd_version: "1.7.14"  # If required
   containerd_sandbox_image: "registry.k8s.io/pause:3.10"  # Verify for new version
   ```

3. **Run upgrade on control planes first (one at a time for prod):**
   ```bash
   # Dev: single control plane
   ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --limit control_plane

   # Prod: ONE control plane at a time!
   ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --limit devvm1-ha --ask-vault-pass
   # Verify healthy, then repeat for devvm2-ha, devvm3-ha
   ```

4. **Upgrade workers:**
   ```bash
   ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --limit workers
   # or prod:
   ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --limit workers --ask-vault-pass
   ```

5. **Verify:**
   ```bash
   kubectl get nodes -o wide
   kubectl version
   ```

### Upgrade CNI (Calico)

1. **Update version in group_vars/all.yml:**
   ```yaml
   calico_version: "v3.28.0"
   calico_manifests_url: "https://raw.githubusercontent.com/projectcalico/calico/{{ calico_version }}/manifests"
   ```

2. **Apply new manifests:**
   ```bash
   ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --tags install_cni
   # or prod:
   ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --tags install_cni --ask-vault-pass
   ```

3. **Verify Calico pods:**
   ```bash
   kubectl get pods -n calico-system -o wide
   kubectl get pods -n calico-apiserver -o wide
   ```

### Upgrade containerd

1. **Update version in group_vars/all.yml:**
   ```yaml
   containerd_version: "1.7.14"
   ```

2. **Run on all nodes:**
   ```bash
   ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml --tags containerd
   ```

3. **Verify:**
   ```bash
   crictl info | grep -A5 "runtimeVersion"
   systemctl status containerd
   ```

---

## Backup & Restore

### Backup etcd (Production Critical)

```bash
# On each control plane (or first control plane):
# 1. Create snapshot
ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /backup/etcd-snapshot-$(date +%F-%H%M).db

# 2. Verify snapshot
ETCDCTL_API=3 etcdctl --write-out=table snapshot status /backup/etcd-snapshot-$(date +%F-%H%M).db

# 3. Copy to secure off-site storage
scp /backup/etcd-snapshot-*.db backup-server:/secure/location/
```

### Backup kubeconfig Files

```bash
# On control machine
mkdir -p ~/.kube/backups/$(date +%F)
cp ~/.kube/config-k8s-dev ~/.kube/backups/$(date +%F)/
cp ~/.kube/config-k8s-prod ~/.kube/backups/$(date +%F)/

# Backup entire .kube directory
tar -czf ~/.kube/backups/kubeconfig-backup-$(date +%F).tar.gz ~/.kube/config-k8s-*
```

### Backup Cluster Resources (GitOps Style)

```bash
# Export all resources to YAML (for disaster recovery reference)
mkdir -p cluster-backup-$(date +%F)
kubectl get all,cm,secret,ingress,pvc,pv,networkpolicy,role,rolebinding,clusterrole,clusterrolebinding,sa -A -o yaml > cluster-backup-$(date +%F)/all-resources.yaml

# Or use velero for proper backup/restore (recommended for production)
# velero install --provider aws --plugins velero/velero-plugin-for-aws:v1.8.0 --bucket my-bucket --backup-location-config region=us-east-1
# velero backup create daily-backup-$(date +%F)
```

### Restore etcd (Disaster Recovery)

> ⚠️ **Only on stopped cluster** - Requires all control planes down

```bash
# 1. Stop kubelet on all control planes
systemctl stop kubelet

# 2. Restore snapshot on FIRST control plane only
ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot restore /backup/etcd-snapshot-2024-01-15-0300.db \
  --name=devvm1-ha \
  --initial-cluster=devvm1-ha=https://10.20.0.21:2380,devvm2-ha=https://10.20.0.22:2380,devvm3-ha=https://10.20.0.23:2380 \
  --initial-cluster-token=etcd-cluster-1 \
  --initial-advertise-peer-urls=https://10.20.0.21:2380

# 3. Start etcd on first control plane
systemctl start etcd

# 4. Verify etcd health
etcdctl endpoint health --cluster

# 5. Start kubelet on first control plane
systemctl start kubelet

# 6. Join remaining control planes (they will sync from first)
# Run normal join process via Ansible playbook
```

---

## Troubleshooting

### Common Issues & Solutions

#### 1. Node NotReady

```bash
# Check kubelet logs
journalctl -u kubelet -f -n 100

# Common causes:
# - Swap not disabled: swapon --show (should be empty)
# - Containerd not running: systemctl status containerd
# - CNI not ready: kubectl get pods -n calico-system
# - Disk pressure: df -h /var/lib/kubelet
```

#### 2. Pods Stuck in Pending

```bash
# Check events
kubectl describe pod <pod-name> -n <namespace>

# Common causes:
# - Insufficient resources: kubectl top nodes
# - No matching node selector/taint toleration
# - PVC not bound: kubectl get pvc -A
# - CNI not ready: kubectl get pods -n calico-system
```

#### 3. Join Token Expired

```bash
# Playbook auto-generates fresh tokens on re-run
# Or manually on control plane:
kubeadm token create --print-join-command

# For control plane join (includes cert key):
kubeadm token create --print-join-command --certificate-key $(kubeadm init phase upload-certs --upload-certs | tail -1)
```

#### 4. HAProxy Not Starting (Production)

```bash
# Check SELinux
getenforce
# If Enforcing:
setsebool -P haproxy_connect_any on
semanage port -a -t http_port_t -p tcp 64430
semanage port -a -t http_port_t -p tcp 9000

# Check config syntax
haproxy -c -f /etc/haproxy/haproxy.cfg

# Check logs
journalctl -u haproxy -f
```

#### 5. VIP Not Failing Over (Production)

```bash
# Check Keepalived logs
journalctl -u keepalived -f

# Check VRRP packets
tcpdump -i enp1s0 vrrp

# Verify track script
# /etc/keepalived/track_haproxy.sh should return 0 when HAProxy healthy
```

#### 6. Certificate Expiration

```bash
# Check expiration
kubeadm certs check-expiration

# Renew all certs (run on each control plane)
kubeadm certs renew all

# Restart control plane components
systemctl restart kubelet
# Or let kubelet auto-restart via static pod updates
```

### Log Locations

| Component | Log Command |
|-----------|-------------|
| Kubelet | `journalctl -u kubelet -f` |
| Containerd | `journalctl -u containerd -f` |
| HAProxy | `journalctl -u haproxy -f` |
| Keepalived | `journalctl -u keepalived -f` |
| API Server | `kubectl logs -n kube-system kube-apiserver-<node>` |
| Controller Manager | `kubectl logs -n kube-system kube-controller-manager-<node>` |
| Scheduler | `kubectl logs -n kube-system kube-scheduler-<node>` |
| Etcd | `kubectl logs -n kube-system etcd-<node>` |
| Calico | `kubectl logs -n calico-system -l k8s-app=calico-node` |

---

## Security Hardening

### Production Checklist (Run After Deployment)

- [ ] **Ansible Vault:** All passwords encrypted (`keepalived_auth_pass`, `haproxy_stats_password`)
- [ ] **Rotate certificates:** `kubeadm certs renew all` (schedule quarterly)
- [ ] **Enable audit logging:** Configure in kubeadm config (already in template)
- [ ] **Restrict API server:** Firewall rules limiting access to known CIDRs
- [ ] **RBAC:** Review and minimize cluster-admin bindings
- [ ] **Pod Security Standards:** Enable restricted profile on namespaces
- [ ] **Network Policies:** Default deny + explicit allow
- [ ] **Secrets encryption:** Enable encryption at rest for etcd
- [ ] **Image scanning:** Admission controller for image vulnerability scanning
- [ ] **Runtime security:** Falco or similar for runtime threat detection

### Apply Default Deny Network Policy (Calico)

```bash
# Apply to each namespace (except kube-system, calico-*)
kubectl apply -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-all
  namespace: <namespace>
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  - Egress
EOF
```

### Enable Pod Security Standards

```bash
# Label namespace for restricted profile
kubectl label namespace <namespace> \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/audit=restricted \
  pod-security.kubernetes.io/warn=restricted
```

---

## Emergency Procedures

### Complete Cluster Restore (Disaster Recovery)

1. **Provision fresh VMs** with same IPs/hostnames
2. **Update inventory** with new ansible_host IPs if changed
3. **Run full deployment:**
   ```bash
   ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --ask-vault-pass
   ```
4. **Restore etcd snapshot** (see Backup & Restore section)
5. **Restore kubeconfigs** from backup
6. **Verify all workloads** redeployed correctly

### Control Plane Failure (Production - Single Node Down)

```bash
# 1. Verify HAProxy removed failed backend
curl -u admin:password http://10.20.0.20:9000/stats

# 2. Verify VIP moved to healthy node
ssh soa@devvm1-ha "ip addr show | grep 10.20.0.20"
ssh soa@devvm2-ha "ip addr show | grep 10.20.0.20"

# 3. Check failed node logs
journalctl -u kubelet -f
journalctl -u containerd -f

# 4. If node recoverable: reboot or restart services
systemctl restart kubelet containerd

# 5. If node unrecoverable: remove from cluster (see Scaling Operations)
```

### etcd Quorum Lost (Production - 2+ Control Planes Down)

> ⚠️ **Requires etcd disaster recovery** - See Backup & Restore section

1. Stop kubelet on surviving control plane(s)
2. Restore etcd from latest snapshot on ONE node
3. Start etcd, verify health
4. Start kubelet on that node
5. Re-join other control planes (they will sync from restored etcd)

### Split Brain (Production - Multiple VIPs Active)

```bash
# 1. Check VRRP state on all CPs
for host in devvm1-ha devvm2-ha devvm3-ha; do
  ssh soa@$host "cat /proc/net/vrrp"
done

# 2. Force single master: stop keepalived on all but one
systemctl stop keepalived  # on backup nodes

# 3. Restart keepalived on desired master first
systemctl start keepalived  # on master

# 4. Then start on backups
systemctl start keepalived  # on backups
```

---

## Quick Reference Commands

```bash
# Set kubeconfig
export KUBECONFIG=~/.kube/config-k8s-dev    # Dev
export KUBECONFIG=~/.kube/config-k8s-prod   # Prod

# Deploy
ansible-playbook -i inventories/dev/hosts.ini deploy-cluster.yml
ansible-playbook -i inventories/prod/hosts.ini deploy-cluster.yml --ask-vault-pass

# Verify
kubectl get nodes -o wide
kubectl get pods -A -o wide
kubectl get componentstatuses

# Scale worker
# 1. Add to inventory
# 2. ansible-playbook -i inventories/... deploy-cluster.yml --limit <new-worker>

# Upgrade K8s patch
# 1. Edit group_vars/all.yml: kubernetes_version
# 2. Run playbook on CPs first, then workers

# Backup etcd
ETCDCTL_API=3 etcdctl snapshot save /backup/etcd-$(date +%F).db

# Check certs
kubeadm certs check-expiration
kubeadm certs renew all
```

---

## Related Documentation

- [Architecture Deep Dive](architecture.md) - Design decisions and dev/prod comparison
- [README.md](../README.md) - Project overview and quick start
- [Utility Scripts](scripts.md) - Non-deployment scripts documentation
- [Ansible Vault Guide](https://docs.ansible.com/ansible/latest/user_guide/vault.html) - Secrets management

---

*Last updated: 2026-12-03*
*Runbook version: 1.0*