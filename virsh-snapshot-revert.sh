#!/usr/bin/env bash
# =============================================================================
# VIRSH SNAPSHOT REVERT — Revert all 4 VMs to 'updated23-11-26' snapshot
# =============================================================================
# Run on the KVM host (dev01)
# =============================================================================

set -Eeuo pipefail

# Configuration
VM_PREFIX="centos-stream10-vm"
SNAPSHOT_PREFIX="vm"           # Snapshot naming: vm1-updated23-11-26, vm2-updated23-11-26, etc.
SNAPSHOT_SUFFIX="updated23-11-26"
VM_COUNT=4

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log()   { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*" >&2; }
die()   { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

# Check running as root (needed for virsh)
[[ $EUID -eq 0 ]] || die "Run as root (sudo)"

# Verify all VMs exist
log "Verifying VMs exist..."
for i in $(seq 1 $VM_COUNT); do
    VM_NAME="${VM_PREFIX}${i}"
    virsh dominfo "$VM_NAME" &>/dev/null || die "VM $VM_NAME not found"
    log "  Found: $VM_NAME"
done

# Verify snapshots exist
log "Verifying snapshots exist..."
for i in $(seq 1 $VM_COUNT); do
    VM_NAME="${VM_PREFIX}${i}"
    SNAPSHOT_NAME="vm${i}-${SNAPSHOT_SUFFIX}"
    virsh snapshot-info "$VM_NAME" "$SNAPSHOT_NAME" &>/dev/null || die "Snapshot $SNAPSHOT_NAME not found for $VM_NAME"
    log "  Found snapshot: $SNAPSHOT_NAME on $VM_NAME"
done

# Confirm
echo
read -rp "Revert ALL 4 VMs to snapshot 'vm*-${SNAPSHOT_SUFFIX}'? This will destroy current state. [y/N] " confirm
[[ "$confirm" =~ ^[Yy]$ ]] || die "Aborted"

# Revert each VM
log "Reverting VMs to snapshots..."
for i in $(seq 1 $VM_COUNT); do
    VM_NAME="${VM_PREFIX}${i}"
    SNAPSHOT_NAME="vm${i}-${SNAPSHOT_SUFFIX}"

    log "Reverting $VM_NAME -> $SNAPSHOT_NAME"

    # Shutdown if running
    if virsh domstate "$VM_NAME" | grep -q "running"; then
        log "  Shutting down $VM_NAME..."
        virsh shutdown "$VM_NAME"
        # Wait for shutdown
        timeout=60
        while virsh domstate "$VM_NAME" | grep -q "running" && [[ $timeout -gt 0 ]]; do
            sleep 2
            ((timeout-=2))
        done
        if virsh domstate "$VM_NAME" | grep -q "running"; then
            warn "  Force destroying $VM_NAME..."
            virsh destroy "$VM_NAME"
        fi
    fi

    # Revert to snapshot
    log "  Reverting to snapshot..."
    virsh snapshot-revert "$VM_NAME" "$SNAPSHOT_NAME" --running

    log "  Done: $VM_NAME reverted"
done

log "All 4 VMs reverted to '*${SNAPSHOT_SUFFIX}' snapshots"
log "VMs are now running with the reverted state"