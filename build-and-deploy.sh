#!/usr/bin/env bash
set -euo pipefail

nix build .#iso
scp result/iso/*.iso bigpuffer:/var/lib/libvirt/ISO/
echo "ISO copied to bigpuffer:/var/lib/libvirt/ISO/"
