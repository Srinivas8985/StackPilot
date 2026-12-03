#!/usr/bin/env bash
# ==============================================================================
# StackPilot - Puppet Dependency Verification Script (Read-Only)
# ==============================================================================
# Usage:
#   ./infrastructure/puppet/scripts/verify-dependencies.sh <DEDICATED_PRIVATE_IP>
#
# Example:
#   ./infrastructure/puppet/scripts/verify-dependencies.sh 172.31.22.95
# ==============================================================================

set -uo pipefail

if [ "$#" -lt 1 ] || [ -z "${1:-}" ]; then
  echo "Usage: $0 <DEDICATED_PRIVATE_IP>"
  echo "Example: $0 172.31.22.95"
  exit 2
fi

TARGET_IP="$1"
SSH_USER="${SSH_USER:-ubuntu}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/stackpilot-demo-key.pem}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST_PATH="${SCRIPT_DIR}/../manifests/verify.pp"

if [ ! -f "$MANIFEST_PATH" ]; then
  echo "[ERROR] Puppet manifest not found: $MANIFEST_PATH"
  exit 1
fi

if [ ! -f "$SSH_KEY" ]; then
  echo "[ERROR] SSH private key not found at: $SSH_KEY"
  exit 1
fi

SSH_OPTS=(
  -i "$SSH_KEY"
  -o BatchMode=yes
  -o StrictHostKeyChecking=accept-new
  -o ConnectTimeout=10
)

echo "============================================================"
echo "StackPilot Puppet Dependency Verification (--noop)"
echo "Target Dedicated EC2 : ${SSH_USER}@${TARGET_IP}"
echo "Manifest             : ${MANIFEST_PATH}"
echo "============================================================"

# 1. Verify SSH connectivity and Puppet Agent availability
REMOTE_PREFLIGHT=$(ssh "${SSH_OPTS[@]}" "${SSH_USER}@${TARGET_IP}" '
  if command -v puppet >/dev/null 2>&1; then
    command -v puppet
  elif [ -x /opt/puppetlabs/bin/puppet ]; then
    echo "/opt/puppetlabs/bin/puppet"
  else
    echo "NO_PUPPET"
  fi
' 2>&1)
SSH_EXIT=$?

if [ "$SSH_EXIT" -ne 0 ]; then
  echo "[ERROR] SSH connection to ${SSH_USER}@${TARGET_IP} failed (exit ${SSH_EXIT}):"
  echo "$REMOTE_PREFLIGHT"
  exit 1
fi

PUPPET_BIN=$(echo "$REMOTE_PREFLIGHT" | tail -n 1 | tr -d '\r')
if [ "$PUPPET_BIN" = "NO_PUPPET" ] || [ -z "$PUPPET_BIN" ]; then
  echo "[ERROR] Prerequisite missing: Puppet Agent is not installed on ${TARGET_IP}."
  echo "Install Puppet Agent on the Dedicated EC2 (e.g. 'sudo apt-get update && sudo apt-get install -y puppet') and re-run."
  exit 1
fi

echo "Puppet binary        : ${PUPPET_BIN}"
echo "------------------------------------------------------------"

# 2. Run puppet apply --noop remotely (read-only)
REMOTE_TMP="/tmp/stackpilot-verify-$$.pp"
PUPPET_OUTPUT=$(ssh "${SSH_OPTS[@]}" "${SSH_USER}@${TARGET_IP}" \
  "cat > '${REMOTE_TMP}'; sudo '${PUPPET_BIN}' apply --noop --detailed-exitcodes --color=false '${REMOTE_TMP}'; RC=\$?; rm -f '${REMOTE_TMP}'; exit \$RC" \
  < "$MANIFEST_PATH" 2>&1)
PUPPET_EXIT=$?

# puppet apply --detailed-exitcodes:
#   0 = no changes needed (all OK)
#   2 = changes would be made in noop (missing package / stopped service)
#   1, 4, 6 = Puppet execution/catalog error
if [ "$PUPPET_EXIT" -ne 0 ] && [ "$PUPPET_EXIT" -ne 2 ]; then
  echo "[ERROR] Puppet execution failed on ${TARGET_IP} (exit ${PUPPET_EXIT}):"
  echo "$PUPPET_OUTPUT"
  exit 1
fi

# 3. Parse results and print clean terminal report
FAILURES=0

check_package() {
  local pkg="$1"
  local label="$2"
  if echo "$PUPPET_OUTPUT" | grep -qE "Package\[${pkg}\]/ensure:.*should be '(present|installed)'"; then
    printf "%-14s %s (%s)\n" "[MISSING]" "$label" "$pkg"
    FAILURES=$((FAILURES + 1))
  else
    printf "%-14s %s (%s)\n" "[OK]" "$label" "$pkg"
  fi
}

check_service() {
  local svc="$1"
  local label="$2"
  if echo "$PUPPET_OUTPUT" | grep -qE "Service\[${svc}\]/ensure:.*should be 'running'"; then
    printf "%-14s %s (%s)\n" "[NOT RUNNING]" "$label" "$svc"
    FAILURES=$((FAILURES + 1))
  else
    printf "%-14s %s (%s)\n" "[OK]" "$label" "$svc"
  fi
}

check_package "docker-ce"             "Docker"
check_package "docker-compose-plugin" "Docker Compose plugin"
check_package "git"                   "Git"
check_package "curl"                  "curl"
check_package "nagios-nrpe-server"    "Nagios NRPE server"
check_package "monitoring-plugins"    "Nagios monitoring plugins"
check_service "docker"                "Docker service"
check_service "nagios-nrpe-server"    "NRPE service"

echo "------------------------------------------------------------"
if [ "$PUPPET_EXIT" -eq 0 ] && [ "$FAILURES" -eq 0 ]; then
  echo "Result: ALL DEPENDENCIES VERIFIED (exit 0)"
  exit 0
else
  echo "Result: VERIFICATION FAILED (${FAILURES} issue(s) detected)"
  exit 1
fi

