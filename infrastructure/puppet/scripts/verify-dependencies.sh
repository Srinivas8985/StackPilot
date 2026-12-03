#!/usr/bin/env bash
# ==============================================================================
# StackPilot - Puppet Dependency Verification Script (Read-Only --noop)
# ==============================================================================
# Usage:
#   ./infrastructure/puppet/scripts/verify-dependencies.sh <DEDICATED_PRIVATE_IP>
#
# Example:
#   ./infrastructure/puppet/scripts/verify-dependencies.sh 172.31.29.207
# ==============================================================================

set -uo pipefail

if [ "$#" -lt 1 ] || [ -z "${1:-}" ]; then
  echo "Usage: $0 <DEDICATED_PRIVATE_IP>"
  echo "Example: $0 172.31.29.207"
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

# 1. Verify SSH connectivity and ensure Puppet Agent is installed (no Puppet Server)
REMOTE_PREP=$(ssh "${SSH_OPTS[@]}" "${SSH_USER}@${TARGET_IP}" '
  set -e
  if [ -x /opt/puppetlabs/bin/puppet ]; then
    echo "PUPPET_READY:/opt/puppetlabs/bin/puppet"
    exit 0
  elif command -v puppet >/dev/null 2>&1; then
    echo "PUPPET_READY:$(command -v puppet)"
    exit 0
  fi

  echo "Puppet Agent not found. Installing official Puppet Agent..." >&2

  if [ ! -f /etc/os-release ]; then
    echo "ERROR: Cannot detect Ubuntu version (/etc/os-release missing)." >&2
    exit 10
  fi
  . /etc/os-release
  CODENAME="${VERSION_CODENAME:-}"
  if [ -z "$CODENAME" ] && command -v lsb_release >/dev/null 2>&1; then
    CODENAME="$(lsb_release -cs)"
  fi
  if [ -z "$CODENAME" ]; then
    echo "ERROR: Unable to determine Ubuntu codename." >&2
    exit 11
  fi

  DEB_URL="https://apt.puppet.com/puppet8-release-${CODENAME}.deb"
  DEB_TMP="/tmp/puppet-release-${CODENAME}.deb"

  if ! curl -fsSL "$DEB_URL" -o "$DEB_TMP"; then
    DEB_URL="https://apt.puppet.com/puppet7-release-${CODENAME}.deb"
    if ! curl -fsSL "$DEB_URL" -o "$DEB_TMP"; then
      echo "ERROR: Failed to download Puppet APT repository package for Ubuntu ${CODENAME}." >&2
      exit 12
    fi
  fi

  sudo dpkg -i "$DEB_TMP" >/dev/null
  rm -f "$DEB_TMP"

  sudo apt-get update -y >/dev/null
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y puppet-agent >/dev/null

  if [ ! -x /opt/puppetlabs/bin/puppet ]; then
    echo "ERROR: Puppet executable not found at /opt/puppetlabs/bin/puppet after installation." >&2
    exit 13
  fi

  echo "PUPPET_READY:/opt/puppetlabs/bin/puppet"
' 2>&1)
PREP_EXIT=$?

if [ "$PREP_EXIT" -ne 0 ]; then
  echo "[ERROR] Remote SSH or Puppet Agent setup failed on ${TARGET_IP} (exit ${PREP_EXIT}):"
  echo "$REMOTE_PREP"
  exit 1
fi

PUPPET_BIN=$(echo "$REMOTE_PREP" | grep -E '^PUPPET_READY:' | tail -n 1 | cut -d: -f2- | tr -d '\r')
if [ -z "$PUPPET_BIN" ]; then
  echo "[ERROR] Could not resolve Puppet Agent binary on ${TARGET_IP}."
  echo "$REMOTE_PREP"
  exit 1
fi

echo "Puppet binary        : ${PUPPET_BIN}"
echo "------------------------------------------------------------"

# 2. Transfer verify.pp and execute in standalone --noop mode (strictly read-only)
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
TOTAL_CHECKS=8
PASSED_CHECKS=0
FAILED_CHECKS=0

check_package() {
  local pkg="$1"
  local label="$2"
  if echo "$PUPPET_OUTPUT" | grep -qE "Package\[${pkg}\]/ensure:.*should be '(present|installed)'"; then
    printf "%-14s %s (%s)\n" "[MISSING]" "$label" "$pkg"
    FAILED_CHECKS=$((FAILED_CHECKS + 1))
  else
    printf "%-14s %s (%s)\n" "[OK]" "$label" "$pkg"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
  fi
}

check_service() {
  local svc="$1"
  local label="$2"
  if echo "$PUPPET_OUTPUT" | grep -qE "Service\[${svc}\]/ensure:.*should be 'running'"; then
    printf "%-14s %s (%s)\n" "[NOT RUNNING]" "$label" "$svc"
    FAILED_CHECKS=$((FAILED_CHECKS + 1))
  else
    printf "%-14s %s (%s)\n" "[OK]" "$label" "$svc"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
  fi
}

check_package "docker-ce"             "Docker"
check_package "docker-compose-plugin" "Docker Compose plugin"
check_package "git"                   "Git"
check_package "curl"                  "cURL"
check_package "nagios-nrpe-server"    "NRPE server"
check_package "monitoring-plugins"    "Nagios plugins"
check_service "docker"                "Docker service"
check_service "nagios-nrpe-server"    "NRPE service"

echo "------------------------------------------------------------"
echo "Summary: Total=${TOTAL_CHECKS} | Passed=${PASSED_CHECKS} | Failed=${FAILED_CHECKS}"
if [ "$PUPPET_EXIT" -eq 0 ] && [ "$FAILED_CHECKS" -eq 0 ]; then
  echo "Overall Status: PASS (all dependencies installed and running)"
  exit 0
else
  echo "Overall Status: FAIL (${FAILED_CHECKS} issue(s) detected)"
  exit 1
fi
