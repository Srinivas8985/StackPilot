# ==============================================================================
# StackPilot Read-Only Dependency Verification Manifest
# ==============================================================================
# Usage (read-only):
#   sudo puppet apply --noop --detailed-exitcodes --color=false verify.pp
#
# IMPORTANT: Always run with --noop. This manifest is strictly for verification
# and must not be used to install, remove, or restart packages/services.
# ==============================================================================

package { 'docker-ce':
  ensure => present,
}

package { 'docker-compose-plugin':
  ensure => present,
}

package { 'git':
  ensure => present,
}

package { 'curl':
  ensure => present,
}

package { 'nagios-nrpe-server':
  ensure => present,
}

package { 'monitoring-plugins':
  ensure => present,
}

service { 'docker':
  ensure => running,
}

service { 'nagios-nrpe-server':
  ensure => running,
}

