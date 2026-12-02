#!/usr/bin/env bash
# ==============================================================================
# StackPilot - Least-Privilege Nagios Core 4 Permissions Setup (Ubuntu)
# ==============================================================================
# Configures minimal permissions so the StackPilot Node.js backend (default user:
# ubuntu) can:
#   1. Write/remove host .cfg files in /etc/nagios4/conf.d/
#   2. Read /var/lib/nagios4/status.dat and write to /var/lib/nagios4/rw/nagios.cmd
#   3. Validate config (`nagios4 -v /etc/nagios4/nagios.cfg`) and reload `nagios4`
#      via a narrowly scoped sudoers rule (never chmod 777 or unrestricted root).
# ==============================================================================

set -euo pipefail

BACKEND_USER="${1:-ubuntu}"
NAGIOS_CONF_DIR="/etc/nagios4/conf.d"
NAGIOS_RW_DIR="/var/lib/nagios4/rw"
NAGIOS_VAR_DIR="/var/lib/nagios4"
SUDOERS_FILE="/etc/sudoers.d/stackpilot-nagios4"

echo "Configuring least-privilege Nagios Core 4 permissions for user: ${BACKEND_USER}"

# 1. Add backend user to nagios group
usermod -aG nagios "${BACKEND_USER}"

# 2. Allow nagios group to write/manage host definitions in /etc/nagios4/conf.d (no 777)
mkdir -p "${NAGIOS_CONF_DIR}"
chown -R root:nagios "${NAGIOS_CONF_DIR}"
chmod 2775 "${NAGIOS_CONF_DIR}"

# 3. Allow nagios group read access to status.dat and write access to nagios.cmd pipe
if [ -d "${NAGIOS_VAR_DIR}" ]; then
  chgrp nagios "${NAGIOS_VAR_DIR}"
  chmod 0755 "${NAGIOS_VAR_DIR}"
fi
if [ -d "${NAGIOS_RW_DIR}" ]; then
  chgrp nagios "${NAGIOS_RW_DIR}"
  chmod 2770 "${NAGIOS_RW_DIR}"
fi

# 4. Narrowly scoped sudoers rule for config validation and service reload only
cat <<EOF > "${SUDOERS_FILE}"
# StackPilot least-privilege Nagios Core 4 control
${BACKEND_USER} ALL=(root) NOPASSWD: /usr/sbin/nagios4 -v /etc/nagios4/nagios.cfg
${BACKEND_USER} ALL=(root) NOPASSWD: /bin/systemctl reload nagios4
${BACKEND_USER} ALL=(root) NOPASSWD: /usr/bin/systemctl reload nagios4
EOF
chmod 0440 "${SUDOERS_FILE}"
visudo -cf "${SUDOERS_FILE}"

echo "Validating Nagios configuration..."
sudo -u "${BACKEND_USER}" sudo -n /usr/sbin/nagios4 -v /etc/nagios4/nagios.cfg

echo "Nagios Core 4 least-privilege permissions configured successfully."

