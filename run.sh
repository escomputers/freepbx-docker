#!/usr/bin/env bash
set -eo pipefail

readonly default_rtp_range=16384-32767
readonly rtp_prefix=freepbx-docker:rtp

# Help message
usage() {
  cat <<EOF
Usage: bash run.sh [OPTION]

  (no option)         Start the project and prompt to install FreePBX if not already configured.
  --install-freepbx   Install FreePBX in the running project.
  --rtp [START-END]   Configure host RTP forwarding (UDP $default_rtp_range by default).
  --remove-rtp        Remove this project's managed RTP rules.
  --clean-all         Delete the Compose project and its volumes after confirmation.
  --help              Show this help.

RTP commands require firewall privileges. Starting or deleting the project
leaves the project's RTP rules unchanged.
EOF
}

# Error helper that prints the message to stderr and exits with a non-zero status.
fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

# Check that each file exists, is a regular file, is readable, and is not empty.
check_credentials() {
  local file problem
  local invalid=0
  for file in "$@"; do
    if [[ ! -e "$file" ]]; then
      problem="Missing required file"
    elif [[ ! -f "$file" || ! -r "$file" ]]; then
      problem="Cannot read required file"
    elif [[ ! -s "$file" ]]; then
      problem="Empty required file"
    else
      continue
    fi
    printf 'ERROR: %s: %s\n' "$problem" "$file" >&2
    invalid=1
  done
  return "$invalid"
}

# Return true if both stdin and stdout are connected to a terminal.
interactive() {
  [[ -t 0 && -t 1 ]]
}

install_freepbx() {
  local password tty_option=-T
  if interactive; then
    tty_option=-it
  fi

  # Read separately so a failed read cannot silently pass an empty password.
  password=$(cat freepbxuser_password.txt)
  [[ -n "$password" ]] || fail "Empty password in freepbxuser_password.txt"

  docker compose exec "$tty_option" -w /usr/local/src/freepbx freepbx \
    php install -n --dbuser=freepbxuser --dbpass="$password" --dbhost=db
  # Start module services installed after Asterisk was first started.
  docker compose exec "$tty_option" freepbx fwconsole restart
  echo "To configure RTP forwarding on this host, run: sudo bash run.sh --rtp"
}

start_project() {
  local config answer
  check_credentials mysql_root_password.txt freepbxuser_password.txt sasl_passwd.txt
  docker compose up -d --wait --wait-timeout 600
  if ! interactive; then
    return 0
  fi

  # An exec failure must never look like a fresh installation.
  config=$(docker compose exec -T freepbx sh -c '
    if [ -f /etc/freepbx.conf ]; then
      echo present
    elif [ -x /etc ] && [ ! -e /etc/freepbx.conf ] && [ ! -L /etc/freepbx.conf ]; then
      echo absent
    fi
  ')
  case "$config" in
  present) return 0 ;;
  absent) ;;
  *) fail "Could not determine whether FreePBX is configured." ;;
  esac

  while true; do
    read -r -p "Would you like to install FreePBX now? [y/N] " answer ||
      fail "Could not read installation choice."
    case "$answer" in
    [yY] | [yY][eE][sS])
      install_freepbx
      return
      ;;
    [nN] | [nN][oO] | "")
      echo "To install FreePBX later, run: bash run.sh --install-freepbx"
      return
      ;;
    *) echo "Please answer yes or no." ;;
    esac
  done
}

# Return the Compose project name from the environment
project_name() {
  local project
  project=$(docker compose config --environment | sed -n 's/^COMPOSE_PROJECT_NAME=//p') || return 1
  [[ "$project" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || fail "Could not determine the Compose project."
  printf '%s\n' "$project"
}

# Remove the Compose project and its volumes after confirmation.
clean_project() {
  local project confirmation
  project=$(project_name)
  echo "This will delete Compose project '$project' and its data volumes."
  if read -r -p "Continue? (yes/no) " confirmation && [[ "$confirmation" == yes ]]; then
    exec docker compose -p "$project" down --volumes
  fi
  echo "Cleanup aborted."
}

# Detect the default egress interface for the host's routing table.
get_default_iface() {
  ip -o -4 route get 1.1.1.1 |
    awk '{for (i=1; i<=NF; i++) if ($i=="dev") {print $(i+1); exit}}'
}

# Get FreePBX container's IPv4 address on its single network
freepbx_address() {
  local container address
  container=$(docker compose ps -q freepbx) || return 1
  [[ -n "$container" ]] || fail "FreePBX is not running. Start the project before configuring RTP."
  [[ "$container" != *$'\n'* ]] || fail "Found multiple FreePBX containers."
  address=$(docker inspect --format \
    '{{- if and .State.Running (eq (len .NetworkSettings.Networks) 1) -}}
      {{- range .NetworkSettings.Networks -}}
        {{- with .IPAddress -}}
          {{- . -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}' \
    "$container") || return 1
  [[ -n "$address" ]] || fail "Expected one network with an IPv4 address on the running FreePBX container."
  printf '%s\n' "$address"
}

# Treat exit status 1 from iptables -C as a missing rule so the caller can add it.
# For any other failure, print the iptables diagnostic and exit before changing rules.
has_rule() {
  local message status
  if message=$(iptables -w -t "$1" -C "${@:2}" 2>&1); then
    return 0
  else
    status=$?
  fi
  if ((status != 1)); then
    printf '%s\n' "$message" >&2
    exit "$status"
  fi
  return 1
}

# Store the original rule parameters in the iptables comment so removal can
# match the exact rule even after the address, port range, or interface changes.
rtp_rule_tag() {
  local owner=$1 address=$2 ports=$3 iface=${4-}
  printf '%s:%s:%s%s\n' "$owner" "$address" "$ports" "${iface:+:$iface}"
}

rtp_rule() {
  local operation=$1 owner=$2 address=$3 ports=$4 iface=${5-}
  local tag table chain insert
  local -a match target
  tag=$(rtp_rule_tag "$owner" "$address" "$ports" "$iface")
  if [[ -n "$iface" ]]; then
    table=nat
    chain=PREROUTING
    # Append DNAT so existing PREROUTING rules keep precedence.
    insert=-A
    match=(-i "$iface" -p udp --dport "${ports/-/:}")
    target=(-j DNAT --to-destination "$address:$ports")
  else
    table=filter
    chain=DOCKER-USER
    # Insert ACCEPT at the top so matching RTP reaches it before later drops.
    insert=-I
    match=(-p udp -d "$address" --dport "${ports/-/:}")
    target=(-j ACCEPT)
  fi

  # Include the ownership comment in the delete request to preserve equivalent untagged rules.
  local -a managed=("${match[@]}" -m comment --comment "$tag" "${target[@]}")
  if [[ "$operation" == remove ]]; then
    iptables -w -t "$table" -D "$chain" "${managed[@]}" ||
      fail "Could not remove RTP rule '$tag'. Check remaining rules and retry."
    return
  fi

  # Reuse an equivalent untagged rule from an older release or manual setup.
  # Leave it untagged so --remove-rtp preserves it.
  if has_rule "$table" "$chain" "${managed[@]}" ||
    has_rule "$table" "$chain" "${match[@]}" "${target[@]}"; then
    return 0
  fi
  [[ "$operation" == add ]] || fail "Could not verify the RTP rule in $chain."
  iptables -w -t "$table" "$insert" "$chain" "${managed[@]}"
}

prune_rtp_chain() {
  local table=$1 chain=$2 owner=$3 keep_tag=$4
  local rules line tag address ports iface
  local comment_pattern=' -m comment --comment "?([^" ]+)"? -j '

  # List the table so cleanup also works if Docker's chain is already gone.
  rules=$(iptables -w -t "$table" -S)
  while IFS= read -r line; do
    [[ "$line" == "-A $chain "* ]] || continue
    [[ "$line" =~ $comment_pattern ]] || continue
    tag=${BASH_REMATCH[1]}
    [[ "$tag" == "$owner:"* && "$tag" != "$keep_tag" ]] || continue

    IFS=: read -r address ports iface <<<"${tag#"$owner:"}"
    rtp_rule remove "$owner" "$address" "$ports" "$iface"
  done <<<"$rules"
}

prune_rtp_rules() {
  local owner=$1 address=${2-} ports=${3-} iface=${4-}
  local keep_dnat='' keep_accept=''

  if [[ -n "$address" ]]; then
    keep_dnat=$(rtp_rule_tag "$owner" "$address" "$ports" "$iface")
    keep_accept=$(rtp_rule_tag "$owner" "$address" "$ports")
  fi

  # Stop forwarding to the stale destination before withdrawing its ACCEPT rule.
  prune_rtp_chain nat PREROUTING "$owner" "$keep_dnat"
  prune_rtp_chain filter DOCKER-USER "$owner" "$keep_accept"
}

configure_rtp() {
  local range=$1 start end address iface owner
  [[ "$range" =~ ^([0-9]{1,5})-([0-9]{1,5})$ ]] ||
    fail "Expected --rtp START-END with ports between 1 and 65535."
  start=$((10#${BASH_REMATCH[1]}))
  end=$((10#${BASH_REMATCH[2]}))
  ((start >= 1 && end <= 65535 && start < end)) ||
    fail "Invalid RTP range '$range': expected 1 <= START < END <= 65535."
  range="$start-$end"

  owner="$rtp_prefix:$(project_name)"
  address=$(freepbx_address)
  iface=$(get_default_iface)
  [[ -n "$iface" ]] || fail "Could not detect the default egress interface."

  # The two tables cannot be updated atomically. Keep the previous pair
  # until both new rules are in place so a failed run can be retried.
  rtp_rule add "$owner" "$address" "$range"
  rtp_rule add "$owner" "$address" "$range" "$iface"
  rtp_rule verify "$owner" "$address" "$range"
  rtp_rule verify "$owner" "$address" "$range" "$iface"
  prune_rtp_rules "$owner" "$address" "$range" "$iface"
  echo "RTP forwarding configured on $iface for UDP $range to $address."
}

remove_rtp() {
  local owner
  owner="$rtp_prefix:$(project_name)"
  prune_rtp_rules "$owner"
  echo "No managed RTP rules remain for this project."
}

# Entrypoint
if (($# == 0)); then
  start_project
elif [[ "$1" == --rtp && $# -le 2 ]]; then
  configure_rtp "${2-$default_rtp_range}"
elif (($# > 1)); then
  fail "Unexpected arguments. Run 'bash run.sh --help' for usage."
else
  case "$1" in
  --help) usage ;;
  --install-freepbx)
    check_credentials freepbxuser_password.txt
    install_freepbx
    ;;
  --clean-all) clean_project ;;
  --remove-rtp) remove_rtp ;;
  *) fail "Unknown argument: $1. Run 'bash run.sh --help' for usage." ;;
  esac
fi
