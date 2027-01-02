# shellcheck shell=bash
# Serve module: start, stop and logs of the vLLM container.
# Sourced by vllm-serve.sh.
require_defined SCRIPT_DIR load_env compose share_config get_service check_registry_env check_downloaded || return 1
require_defined write_run_target clear_run_target running_service || return 1
require_defined hermes_check hermes_follow || return 1

# Print the Service that stop and logs act on: the running one, which may
# differ from the selection, else the selected one.
active_service() {
  local running
  # Explicit: bash drops errexit inside the callers' $(active_service).
  running="$(running_service)" || return 1
  if [[ -n "${running}" ]]; then
    echo "${running}"
  else
    get_service
  fi
}

cmd_start() {
  load_env
  check_registry_env
  check_downloaded
  hermes_check
  local service
  service="$(get_service)"
  if compose --profile "${service}" ps "${service}" --status running --format '{{.Service}}' | grep -q "^${service}$"; then
    echo "Error: ${service} is already running." >&2
    echo "Stop it first with $(basename "$0") stop." >&2
    return 1
  fi
  # Before stopping another Service, so that a failed pull leaves it running.
  compose --profile "${service}" pull
  # All variants share the relay and the GPU, so only one can run at a time.
  local other others=()
  while IFS= read -r other; do
    [[ "${other}" == vllm-* && "${other}" != "${service}" ]] && others+=("${other}")
  done < <(compose --profile '*' ps --all --format '{{.Service}}')
  if (( ${#others[@]} > 0 )); then
    echo "Stopping other variants: ${others[*]}"
    compose --profile '*' rm --stop --force "${others[@]}"
  fi
  write_run_target
  share_config relay
  compose --profile "${service}" up --detach --remove-orphans
  hermes_follow "${MODEL_ID}"
}

cmd_logs() {
  load_env
  local service
  service="$(active_service)"
  compose logs "${service}" --follow
}

# Stop vLLM, keeping Prometheus and Grafana up so the finished Run stays
# browsable, and the Hermes gateway so its sessions stay readable; --all takes
# them down too (metrics history and sessions are kept).
cmd_stop() {
  load_env
  local service all=""
  [[ "${1:-}" == "--all" ]] && all=1
  if [[ -n "${all}" && -z "${MODEL_ID:-}" ]]; then
    # Nothing selected, but monitoring or the gateway may still run.
    service="$(running_service)"
  else
    service="$(active_service)"
  fi
  clear_run_target
  if [[ -n "${all}" ]]; then
    compose --profile hermes-gateway ${service:+--profile "${service}"} down --remove-orphans
  else
    # With the relay, which would otherwise keep the port in use.
    compose --profile "${service}" rm --stop --force "${service}" relay
  fi
}
