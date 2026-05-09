#!/usr/bin/env bash

PASS=0
FAIL=0

ok()   { echo -e "  [PASS] $*"; ((PASS++)); }
fail() { echo -e "  [FAIL] $*"; ((FAIL++)); }

check() {
  local script="$1"
  echo ""
  echo "=== $script ==="

  if bash -n "$script" 2>/dev/null; then
    ok "syntax check"
  else
    fail "syntax check"
    return
  fi

  if command -v shellcheck &>/dev/null; then
    if shellcheck "$script" 2>/dev/null; then
      ok "shellcheck"
    else
      fail "shellcheck"
    fi
  fi

  local fns=(select_disk ask_hostname ask_user_credentials ask_network_config confirm_destructive partition_disk create_btrfs detect_timezone generate_nixos_config run_install)

  local all_ok=true
  for fn in "${fns[@]}"; do
    if ! grep -Eq "^${fn}\b" "$script"; then
      fail "function $fn not found"
      all_ok=false
    fi
  done
  $all_ok && ok "all functions present"

  if grep -q 'read -r' "$script" && ! grep -q '</dev/tty' "$script"; then
    fail "some read calls lack </dev/tty"
  else
    ok "all read calls use </dev/tty"
  fi

  if grep -q 'AVAILABLE_DISKS' "$script"; then
    fail "uses old AVAILABLE_DISKS instead of disk_names"
  else
    ok "uses disk_names (not AVAILABLE_DISKS)"
  fi
}

check install.sh
check install-nixnas.sh
check install-testing.sh

check_nas_testing() {
  local script="$1"
  echo ""
  echo "=== $script ==="

  if bash -n "$script" 2>/dev/null; then
    ok "syntax check"
  else
    fail "syntax check"
    return
  fi

  if command -v shellcheck &>/dev/null; then
    if shellcheck "$script" 2>/dev/null; then
      ok "shellcheck"
    else
      fail "shellcheck"
    fi
  fi

  local fns=(select_disk partition_disk create_btrfs detect_timezone generate_nixos_config run_install)
  local all_ok=true
  for fn in "${fns[@]}"; do
    if ! grep -Eq "^${fn}\b" "$script"; then
      fail "function $fn not found"
      all_ok=false
    fi
  done
  $all_ok && ok "all functions present"

  if grep -q 'read -r' "$script" && ! grep -q '</dev/tty' "$script"; then
    fail "some read calls lack </dev/tty"
  else
    ok "no interactive read calls"
  fi
}

check_nas_testing install-nas-testing.sh

echo ""
echo "================================"
echo "Results: $PASS passed, $FAIL failed"
echo "================================"
exit $FAIL
