# Utility Scripts Documentation

This document documents non-deployment utility scripts within the project, intended for testing, debugging, or environment state management, not for standard cluster operations.

---

## virsh-snapshot-revert.sh

**Purpose:** To revert all 4 defined KVM VMs (`centos-stream10-vm1` through `centos-stream10-vm4`) to a specific snapshot (`vm*-updated23-11-26`). This is a **DEV/TEST ONLY** operation and will destroy the current state of the VMs.

**When to use:** During initial VM setup validation, testing Ansible state rollback, or when a test environment state must be completely reset to a known baseline. **NEVER use on production infrastructure.**

**Usage:**
1. Ensure the script is executable (`chmod +x virsh-snapshot-revert.sh`).
2. Run as root: `sudo ./virsh-snapshot-revert.sh`
3. Confirm the prompt: It requires explicit `[y]` confirmation before any reversion occurs.

**Prerequisites:**
- Script must run on the KVM host (`dev01`).
- VMs must exist with the correct naming convention (`centos-stream10-vmN`).
- Target snapshot (`updated23-11-26`) must exist for all 4 VMs.

**Related Files:**
- [README.md](../README.md) - Mentioned as a utility script.

---

*Last updated: 2026-12-03*