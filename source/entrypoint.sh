#!/usr/bin/env bash
set -e
bash /usr/local/sbin/apply-security-updates.sh

restore_asterisk_core_documentation() (
  local source_file=/usr/local/share/asterisk/core-en_US.xml
  local destination=/var/lib/asterisk/documentation/core-en_US.xml
  local temporary_file

  # Asterisk uses this XML when initializing Stasis. The XML left by Asterisk 21
  # lacks the taskpool definition required by Asterisk 22 and prevents startup.
  if cmp -s -- "$source_file" "$destination"; then
    return
  fi

  # Stage the new XML beside the destination so a failed copy cannot leave a partial file.
  if ! mkdir -p -- "${destination%/*}" ||
    ! temporary_file=$(mktemp -- "$destination.XXXXXX"); then
    printf 'Failed to prepare Asterisk core documentation at %s\n' "$destination" >&2
    return 1
  fi
  trap 'rm -f -- "$temporary_file"' EXIT

  if ! install -o asterisk -g asterisk -m 0644 -- "$source_file" "$temporary_file" ||
    ! mv -fT -- "$temporary_file" "$destination"; then
    printf 'Failed to restore Asterisk core documentation at %s\n' "$destination" >&2
    return 1
  fi
)

restore_asterisk_core_documentation

ensure_freepbx_cli_links() {
  local cli_name target_path

  for cli_name in fwconsole amportal; do
    target_path="/var/lib/asterisk/bin/${cli_name}"
    if [[ -e "$target_path" ]]; then
      ln -sfn "$target_path" "/usr/sbin/${cli_name}"
    fi
  done
}

ensure_freepbx_cli_links

# Start cron
/usr/sbin/cron &

# Start postfix email service
service postfix start

# Start FreePBX and its module services if already installed.
if [[ -f /etc/freepbx.conf ]]; then
  fwconsole start
else
  # FreePBX requires Asterisk to be running for the install process
  /usr/local/src/freepbx/start_asterisk start &
fi

. /etc/apache2/envvars
exec /usr/sbin/apache2 -D FOREGROUND
