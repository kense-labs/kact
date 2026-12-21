#!/usr/bin/env bash
# Layer 0 (OS Base) Idempotent Provisioner for Linux QEMU Build VMs
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -qq
sudo apt-get install -y -qq build-essential curl git pkg-config rsync zstd clang lld llvm
