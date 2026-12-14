#!/usr/bin/env bash
# Wait until the AEM Password Reset bundle has reset the system users' passwords
# since the AEM service last started, restarting AEM once if it hasn't.
#
# When the repository is restored from a snapshot, the Sling JCR installer can
# scan its watched folders just before the password reset package writes its
# install folder, so the bundle never activates and the passwords are not reset.
# A restart makes the installer rescan and pick the bundle up.

set -o nounset
set -o errexit

if [ "$#" -ne 3 ]; then
  echo "Usage: $0 service log_file timeout_seconds"
  exit 1
fi

service="$1"
log_file="$2"
timeout="$3"
interval=10

# Count only resets at or after the latest service start. Restored logs can
# contain successful resets from an earlier AEM run.
password_reset_since_start() {
  local started timestamp reset_at
  started=$(systemctl show -p ActiveEnterTimestamp --value "$service") || return 1
  [[ -n "$started" ]] || return 1
  started=$(date -d "$started" +%s 2>/dev/null) || return 1

  awk '
    BEGIN { color = sprintf("%c", 27) "\\[[0-?]*[ -/]*m" }
    {
      # Ignore terminal colors and whitespace differences in the log format.
      gsub(color, "")
      gsub(/[[:space:]]+/, " ")

      # Allow thread names or separators after the logger, but require the
      # explicit success message for admin, not a name like admin2.
      if (!match($0, /(^|[. ])passwordreset[.]Activator( |:|\[)/) ||
          substr($0, RSTART + RLENGTH) !~ /Changed the password for admin([^[:alnum:]_-]|$)/) {
        next
      }

      # Find DD.MM.YYYY HH:MM:SS before the logger, even after a prefix such
      # as [AEM - root.log]. Drop fractional seconds for the comparison.
      prefix = substr($0, 1, RSTART - 1)
      if (match(prefix, /[0-9][0-9][.][0-9][0-9][.][0-9][0-9][0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]([.][0-9]+)?[[:space:]]/)) {
        stamp = substr(prefix, RSTART, 19)
        print substr(stamp, 7, 4) "-" substr(stamp, 4, 2) "-" substr(stamp, 1, 2) " " substr(stamp, 12, 8)
      }
    }
  ' "$log_file" 2>/dev/null |
    while IFS= read -r timestamp; do
      if reset_at=$(date -d "$timestamp" +%s 2>/dev/null) && [ "$reset_at" -ge "$started" ]; then
        echo found
        break
      fi
    done | grep -q found
}

wait_for_password_reset() {
  for (( elapsed=0; elapsed<timeout; elapsed+=interval )); do
    if password_reset_since_start; then
      return 0
    fi
    sleep "$interval"
  done
  return 1
}

if wait_for_password_reset; then
  echo "AEM password reset completed"
  exit 0
fi

echo "AEM password reset not seen within ${timeout} seconds, restarting ${service}"
systemctl restart "$service"

if wait_for_password_reset; then
  echo "AEM password reset completed after restarting ${service}"
  exit 0
fi

echo "AEM password reset not seen within ${timeout} seconds after restarting ${service}"
exit 1
