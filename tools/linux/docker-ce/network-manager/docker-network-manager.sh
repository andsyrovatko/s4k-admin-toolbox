#!/usr/bin/env bash
# =============================================================================
# Script Name : docker-network-manager.sh
# Description : Manage Docker external networks with automatic subnet allocation,
#               auto-syncing (external only), status inspection, and sorting.
# Usage       : ./docker-network-manager.sh <COMMAND> [ARGUMENTS]
# Author      : syr4ok (Andrii Syrovatko)
# Version     : 1.4.0
# =============================================================================

# --- STRICT MODE ---
set -euo pipefail
IFS=$'\n\t'

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly CONFIG_FILE="${SCRIPT_DIR}/docker-network-manager.conf"

# Cleanup trap for temporary files
declare -a TEMP_FILES=()
cleanup() {
  local exit_code=$?
  for f in "${TEMP_FILES[@]}"; do
    [[ -n "$f" && -f "$f" ]] && rm -f "$f"
  done
  exit "$exit_code"
}
trap cleanup EXIT INT TERM

make_temp() {
  local tmp
  tmp=$(mktemp)
  TEMP_FILES+=("$tmp")
  echo "$tmp"
}

# Configuration Loader
if [[ -f "$CONFIG_FILE" ]]; then
  # shellcheck source=/dev/null
  source "$CONFIG_FILE"
else
  echo "[Error]: Configuration file not found: $CONFIG_FILE" >&2
  exit 1
fi

touch "$NET_FILE"

log() {
  local level="$1"; shift
  printf '%s [%s] %s\n' "$(date -Is)" "$level" "$*" | tee -a "$LOG_FILE"
}

confirm_action() {
  [[ "${FORCE:-false}" == "true" ]] && return 0

  read -rp "Are you sure you want to delete ALL networks from $NET_FILE? (y/N): " response
  case "$response" in
    [yY][eE][sS]|[yY]) return 0 ;;
    *) log INFO "Operation cancelled by user"; exit 0 ;;
  esac
}

# Check if a Docker network exists
network_exists() {
  docker network ls --format '{{.Name}}' | grep -Fxq "$1"
}

# Return 0 if network was created dynamically by Docker Compose
is_compose_network() {
  local name="$1"
  local project
  project=$(docker network inspect "$name" \
    --format '{{index .Labels "com.docker.compose.project"}}' 2>/dev/null || true)
  [[ -n "$project" ]]
}

# Extract subnet for a specific network
get_network_subnet() {
  local name="$1"
  local subnet
  subnet=$(docker network inspect "$name" \
    --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || true)
  echo "${subnet:-N/A}"
}

# Extract comma-separated list of container names attached to a network
get_network_containers() {
  local name="$1"
  local containers
  containers=$(docker network inspect "$name" \
    --format '{{range .Containers}}{{.Name}}, {{end}}' 2>/dev/null || true)
  containers="${containers%, }"
  echo "${containers:--}"
}

# Safely remove exact line from NET_FILE without sed regex issues
remove_from_net_file() {
  local name="$1"
  local temp_file
  temp_file=$(make_temp)
  grep -Fxv "$name" "$NET_FILE" > "$temp_file" || true
  mv "$temp_file" "$NET_FILE"
}

# Sort networks by the 3rd octet of their IP subnet and rewrite NET_FILE
sort_and_rewrite_config() {
  [[ ! -s "$NET_FILE" ]] && return 0

  local temp_file
  temp_file=$(make_temp)

  while read -u 3 -r line; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue

    local subnet
    subnet=$(get_network_subnet "$line")

    local octet=999
    if [[ "$subnet" =~ ^${BASE_NET//./\\.}\.([0-9]+)\. ]]; then
      octet="${BASH_REMATCH[1]}"
    fi

    printf "%03d %s\n" "$octet" "$line" >> "$temp_file"
  done 3< "$NET_FILE"

  local sorted_file
  sorted_file=$(make_temp)
  sort -n "$temp_file" | awk '{print $2}' > "$sorted_file"
  mv "$sorted_file" "$NET_FILE"
}

# Auto-discover ONLY external Docker bridge networks (skip Compose/dynamic)
sync_networks() {
  local -a active_nets
  mapfile -t active_nets < <(
    docker network ls --filter "driver=bridge" --format '{{.Name}}' \
      | grep -vE '^(bridge|host|none)$' || true
  )

  for net in "${active_nets[@]}"; do
    [[ -z "$net" ]] && continue

    # Skip dynamic networks created by Docker Compose
    if is_compose_network "$net"; then
      continue
    fi

    if ! grep -Fxq "$net" "$NET_FILE"; then
      echo "$net" >> "$NET_FILE"
      log INFO "Auto-synced: added external network '$net' to $NET_FILE"
    fi
  done

  # Clean empty lines
  sed -i '/^[[:space:]]*$/d' "$NET_FILE"

  # Sort config file by subnet rank
  sort_and_rewrite_config
}

# Get list of all subnets currently in use (single docker inspect call)
used_subnets() {
  local escaped_base="${BASE_NET//./\\.}"
  local -a net_ids
  mapfile -t net_ids < <(docker network ls -q)
  [[ ${#net_ids[@]} -eq 0 ]] && return 0

  docker network inspect "${net_ids[@]}" \
    --format '{{range .IPAM.Config}}{{.Subnet}}{{"\n"}}{{end}}' 2>/dev/null \
    | grep -E "^${escaped_base}\." || true
}

# Find next available /24 subnet in configured range
next_free_subnet() {
  local used="$1"
  local i
  for ((i = START_OCTET; i <= END_OCTET; i++)); do
    local subnet="${BASE_NET}.${i}.0/24"
    if ! grep -Fxq "$subnet" <<<"$used"; then
      echo "$subnet"
      return 0
    fi
  done
  log ERROR "no free /24 subnet found in ${BASE_NET}.x.x"
  exit 1
}

# Validate Linux bridge interface name length limit
name_length_check() {
  local name="$1"
  if [[ ${#name} -gt 15 ]]; then
    log WARN "Network name '$name' is too long for a Linux bridge (max 15 chars)."
    return 1
  fi
  return 0
}

# Provision a single Docker external network
provision_single() {
  local name="$1"
  if ! name_length_check "$name"; then
    return 1
  fi
  if network_exists "$name"; then
    log INFO "network already exists name=$name"
    return 0
  fi

  local used subnet gw
  used="$(used_subnets)"
  subnet="$(next_free_subnet "$used")"
  gw="${subnet%0/24}1"

  log INFO "creating external network name=$name subnet=$subnet gateway=$gw"
  docker network create \
    --driver bridge \
    --subnet "$subnet" \
    --gateway "$gw" \
    --opt com.docker.network.bridge.name="$name" \
    --label managed-by=docker-network-manager \
    "$name" >/dev/null

  if ! grep -Fxq "$name" "$NET_FILE"; then
    echo "$name" >> "$NET_FILE"
    log INFO "network name=$name added to $NET_FILE"
    sed -i '/^[[:space:]]*$/d' "$NET_FILE"
  fi

  sort_and_rewrite_config
}

# Provision all networks listed in NET_FILE
provision_from_file() {
  if [[ ! -s "$NET_FILE" ]]; then
    log WARN "NET_FILE is empty"
    return 0
  fi
  log INFO "starting mass provisioning from $NET_FILE"
  while read -u 3 -r line; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
    provision_single "$line" || true
  done 3< "$NET_FILE"
}

# Delete a single Docker network
delete_network() {
  local name="$1"
  if network_exists "$name"; then
    log INFO "deleting network name=$name"
    docker network rm "$name" >/dev/null
    log INFO "network name=$name deleted from docker"
  else
    log WARN "network not found in docker name=$name — cleanup config anyway"
  fi

  if grep -Fxq "$name" "$NET_FILE"; then
    remove_from_net_file "$name"
    log INFO "network name=$name removed from $NET_FILE"
  else
    log INFO "network name=$name not found in $NET_FILE, no cleanup needed"
  fi
}

# Delete all networks listed in NET_FILE
delete_all_from_file() {
  log INFO "deleting all networks listed in $NET_FILE"
  while read -u 3 -r line; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
    delete_network "$line"
  done 3< "$NET_FILE"
}

# Show detailed status of all networks (External + Dynamic/Compose) with containers
show_status() {
  printf "%-25s %-18s %-18s %-9s %s\n" "NETWORK NAME" "TYPE" "IP RANGE" "STATUS" "CONTAINERS"
  printf "%s\n" "------------------------------------------------------------------------------------------"

  # 1. Tracked external networks from NET_FILE
  while read -u 3 -r line; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue

    local status="OFFLINE"
    local subnet="N/A"
    local containers="-"
    local net_type="EXTERNAL"

    if network_exists "$line"; then
      status="ONLINE"
      subnet=$(get_network_subnet "$line")
      containers=$(get_network_containers "$line")
      if is_compose_network "$line"; then
        net_type="DYNAMIC (in file!)"
      fi
    fi

    printf "%-25s %-18s %-18s %-9s %s\n" "$line" "$net_type" "$subnet" "$status" "$containers"
  done 3< "$NET_FILE"

  # 2. Active Docker bridge networks not present in NET_FILE
  local -a active_nets
  mapfile -t active_nets < <(
    docker network ls --filter "driver=bridge" --format '{{.Name}}' \
      | grep -vE '^(bridge|host|none)$' | sort || true
  )

  for net in "${active_nets[@]}"; do
    [[ -z "$net" ]] && continue
    grep -Fxq "$net" "$NET_FILE" && continue

    local subnet containers net_type
    subnet=$(get_network_subnet "$net")
    containers=$(get_network_containers "$net")

    if is_compose_network "$net"; then
      net_type="DYNAMIC"
    else
      net_type="EXTERNAL (unsync)"
    fi

    printf "%-25s %-18s %-18s %-9s %s\n" "$net" "$net_type" "$subnet" "ONLINE" "$containers"
  done
}

# Show general info and usage (no live Docker inspection)
show_info() {
  local tracked_count
  tracked_count=$(grep -cE '^[[:space:]]*[^#[:space:]]' "$NET_FILE" || true)

  echo "--- Docker Network Manager v1.4.0 ---"
  echo "Configured Base : ${BASE_NET}.0.0/16 (Range: .${START_OCTET}.x to .${END_OCTET}.x)"
  echo "Config File     : $(basename "$NET_FILE")"
  echo "Log File        : $(basename "$LOG_FILE")"
  echo "Tracked Networks: $tracked_count"

  echo -e "\n[Usage]"
  echo "  $0 create (c) [name]  - Create single external network and add to file"
  echo "  $0 create (c)         - Create all external networks from file"
  echo "  $0 delete (d) [name]  - Remove network and clean file"
  echo "  $0 delete (d)         - Remove all networks from file"
  echo "  $0 sync   (s)         - Sync active external Docker networks with config file"
  echo "  $0 status (st)        - Show networks (external & dynamic) with attached containers"
  echo "  $0 info   (i)         - Show configuration and usage"
}

case "${1:-info}" in
  [Cc][Rr][Ee][Aa][Tt][Ee]|[Cc])
    if [[ -n "${2:-}" ]]; then
      provision_single "$2"
    else
      provision_from_file
    fi
    ;;
  [Dd][Ee][Ll][Ee][Tt][Ee]|[Dd])
    if [[ -n "${2:-}" ]]; then
      delete_network "$2"
    else
      count=$( (grep -vE '^[[:space:]]*(#|$)' "$NET_FILE" || true) | wc -l | xargs)
      if (( count == 0 )); then
        log INFO "Nothing to delete. $NET_FILE is empty or contains only comments."
        exit 0
      fi
      confirm_action
      delete_all_from_file
    fi
    ;;
  [Ss][Yy][Nn][Cc]|[Ss])
    sync_networks
    log INFO "Synchronization and sorting complete."
    ;;
  [Ss][Tt][Aa][Tt][Uu][Ss]|[Ss][Tt])
    show_status
    ;;
  [Ii][Nn][Ff][Oo]|[Ii])
    show_info
    ;;
  *)
    log ERROR "Unknown command: $1"
    show_info
    exit 1
    ;;
esac

exit 0
