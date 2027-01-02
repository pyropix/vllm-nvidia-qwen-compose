# shellcheck shell=bash
# Readiness and status module: the vLLM URL, the /v1/models ready check,
# running-service detection, the state of the Hermes gateway and status
# rendering. Sourced by vllm-serve.sh.
require_defined load_env compose download_state || return 1
require_defined registry_load registry_ids registry_draft registry_context registry_lookup_service || return 1
require_defined term_paint || return 1

# host:port vLLM is published on; all variants share it. The shell scripts take it from here.
VLLM_ADDR="localhost:8000"
# The same for containers on a network with vLLM (see docker-compose.yml).
# shellcheck disable=SC2034 # used by the metrics and Hermes modules
VLLM_INTERNAL_ADDR="vllm:${VLLM_ADDR##*:}"
# Port the Hermes gateway listens on for Hermes Desktop.
HERMES_PORT=9120
VLLM_MODELS_URL="http://${VLLM_ADDR}/v1/models"

# Print the GET /v1/models response; fails while vLLM does not answer.
query_models() {
  curl -fsS --max-time 5 "${VLLM_MODELS_URL}" 2>/dev/null
}

# Print the model ids of a /v1/models response on stdin, one per line.
served_model_ids() {
  jq -r '.data[].id'
}

# Print the Ready state: "yes (model ids)" or "no (still starting?)".
ready_summary() {
  local response ids
  if response="$(query_models)"; then
    ids="$(served_model_ids <<<"${response}")"
    echo "yes (${ids//$'\n'/, })"
  else
    echo "no (still starting?)"
  fi
}

# Print every running Compose service (one per line). A crash-looping container
# ("restarting") counts: it holds the Service and has to be stopped. Fails when
# docker compose does, so that callers don't mistake that for "none running".
running_services() {
  compose --profile '*' ps --status running --status restarting --format '{{.Service}}'
}

# Print the running vLLM services (one per line). Fails like running_services.
running_vllm_services() {
  local svc services
  services="$(running_services)" || return 1
  while IFS= read -r svc; do
    [[ "${svc}" == vllm-* ]] && echo "${svc}"
  done <<<"${services}"
  return 0
}

# Print the running vLLM Service (the first, should there be several; empty
# when none runs). Fails when docker compose does.
running_service() {
  local services
  services="$(running_vllm_services)" || return 1
  echo "${services%%$'\n'*}"
}

# Print the state of the Hermes gateway: off (the setting), stopped, starting
# (or not answering), running or unknown. Never fails, as it is optional.
hermes_state() {
  local services
  if [[ -z "${HERMES_GATEWAY:-}" ]]; then
    echo off
  elif ! services="$(running_services)"; then
    echo unknown
  elif ! grep -qx hermes-gateway <<<"${services}"; then
    echo stopped
  elif curl -fsS --max-time 5 "http://localhost:${HERMES_PORT}/api/health" >/dev/null 2>&1; then
    echo running
  else
    echo starting
  fi
}

# Print a hermes_state in words.
hermes_state_text() {
  case "$1" in
    stopped)   echo "on, but not running" ;;
    starting)  echo "not answering (still starting?)" ;;
    unknown)   echo "unknown (docker compose failed)" ;;
    *)         echo "$1" ;;
  esac
}

# Print the URL to enter in Hermes Desktop on another machine: the address this
# host uses towards its default route (nothing is sent), else its name.
hermes_url() {
  local host
  host="$(ip -4 route get 192.0.2.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')" || host=""
  echo "http://${host:-$(uname -n)}:${HERMES_PORT}"
}

# Print one "label  value" row of the status table.
# status_row LABEL VALUE: LABEL left-aligned in 10 columns, then one space and VALUE.
status_row() {
  printf "  %-10s %s\n" "$1" "$2"
}

# Print a token count in short form: 262144 is "256K", 1048576 is "1M".
format_tokens() {
  local n="${1:-0}"
  if (( n > 0 && n % 1048576 == 0 )); then
    echo "$((n / 1048576))M"
  elif (( n > 0 && n % 1024 == 0 )); then
    echo "$((n / 1024))K"
  else
    echo "${1:--}"
  fi
}

# Print the "MODEL_ID[:variant]" entry a Service belongs to, or the Service
# name when the registry does not list it.
service_entry() {
  local owner model_id variant
  owner="$(registry_lookup_service "$1")"
  if [[ -z "${owner}" ]]; then
    echo "$1 (not in models.json)"
    return
  fi
  IFS=$'\t' read -r model_id variant <<<"${owner}"
  echo "${model_id}${variant:+:${variant}}"
}

# Print the selected "MODEL_ID[:variant]" entry (empty without a selection).
selected_entry() {
  echo "${MODEL_ID:-}${MODEL_VARIANT:+:${MODEL_VARIANT}}"
}

# Print the width of the Model ID column for the given entries.
model_column_width() {
  local entry width=8
  for entry in "$@"; do
    (( ${#entry} <= width )) || width=${#entry}
  done
  echo "${width}"
}

# print_model_header INDENT WIDTH
print_model_header() {
  term_paint dim "$(printf '%s%-*s  %-7s  %s' "$1" "$2" "Model ID" "Context" "Download")"
  echo ""
}

# print_model_cells WIDTH ENTRY: the Model ID and Context window cells of a row.
print_model_cells() {
  printf '%-*s  %-7s  ' "$1" "$2" "$(format_tokens "$(registry_context "${2%%:*}")")"
}

# Print the Download state of every Model ID, with what is missing.
print_downloads() {
  local ids=() id width state style
  mapfile -t ids < <(registry_ids)
  width="$(model_column_width "${ids[@]}")"
  print_model_header "  " "${width}"
  for id in "${ids[@]}"; do
    state="$(download_state "${id}")"
    style=warn
    [[ "${state}" != complete ]] || style=good
    printf '  '
    print_model_cells "${width}" "${id}"
    term_paint "${style}" "${state}"
    echo ""
  done
}

# print_model_choices ENTRY...: one numbered row per entry to choose from, with
# the selected and the running one marked.
print_model_choices() {
  local entry width number=0 marks running="" selected services svc
  selected="$(selected_entry)"
  # Without an answer from Docker the list only lacks its "running" mark.
  services="$(running_vllm_services)" || services=""
  while IFS= read -r svc; do
    [[ -z "${svc}" ]] || running+="$(service_entry "${svc}")"$'\n'
  done <<<"${services}"
  width="$(model_column_width "$@")"
  print_model_header "      " "${width}"
  for entry in "$@"; do
    number=$((number + 1))
    printf '  %s ' "$(term_paint key "$(printf '%2d)' "${number}")")"
    print_model_cells "${width}" "${entry}"
    if [[ "$(download_state "${entry%%:*}")" == complete ]]; then
      term_paint good "complete"
    else
      term_paint warn "incomplete"
    fi
    marks=""
    [[ "${entry}" != "${selected}" ]] || marks="selected"
    [[ $'\n'"${running}" != *$'\n'"${entry}"$'\n'* ]] || marks+="${marks:+, }running"
    echo "${marks:+  <- ${marks}}"
  done
}

cmd_status() {
  load_env
  registry_load
  local selected draft="" download="-"
  selected="$(selected_entry)"
  # Draft and Download both come from the registry, not from a possibly stale .env.vllm.
  if [[ -n "${MODEL_ID:-}" ]]; then
    draft="$(registry_draft "${MODEL_ID}")"
    download="$(download_state "${MODEL_ID}")"
  fi
  echo ""
  term_paint bold "Running"
  echo ""
  local running svc entry
  if ! running="$(running_vllm_services)"; then
    status_row "Service" "unknown (docker compose failed)"
  elif [[ -z "${running}" ]]; then
    status_row "Service" "none running"
  else
    while IFS= read -r svc; do
      entry="$(service_entry "${svc}")"
      status_row "Service" "${svc}"
      # The Selected section below names the Model ID when it is the same.
      if [[ "${entry}" == "${selected}" ]]; then
        status_row "Selected" "yes"
      else
        status_row "Model ID" "${entry}"
        status_row "Selected" "no (differs from selection)"
      fi
    done <<<"${running}"
    # All variants share one address, so one readiness line covers them.
    status_row "Ready" "$(ready_summary)"
    status_row "API" "http://${VLLM_ADDR}/v1"
  fi
  echo ""
  term_paint bold "Selected"
  echo ""
  status_row "Model ID" "${selected:--}"
  status_row "Draft" "${draft:--}"
  status_row "Download" "${download}"
  echo ""
  term_paint bold "Hermes gateway"
  echo ""
  local gateway
  gateway="$(hermes_state)"
  status_row "Gateway" "$(hermes_state_text "${gateway}")"
  [[ "${gateway}" == off ]] || status_row "URL" "$(hermes_url)"
  echo ""
  term_paint bold "Downloads"
  echo ""
  print_downloads
  echo ""
}

# Check whether vLLM answers GET /v1/models; with --wait, poll until it does.
# Streams: stdout carries only the result (the ready line and the Model IDs),
# so `vllm-serve ready --wait | ...` gets the served models alone. Progress
# ("Waiting for vLLM...") and the not-ready message go to stderr; the exit
# status says ready (0) or not (1).
cmd_ready() {
  local wait="" response ids
  [[ "${1:-}" == "--wait" ]] && wait=1
  while true; do
    if response="$(query_models)"; then
      # Capture first: piping into sed would hide a jq failure.
      ids="$(served_model_ids <<<"${response}")" || return 1
      echo "vLLM is ready. Models:"
      # shellcheck disable=SC2001 # prefixes every line; ${//} cannot anchor per line
      sed 's/^/  /' <<<"${ids}"
      return 0
    fi
    if [[ -z "${wait}" ]]; then
      echo "vLLM is not ready (no answer from ${VLLM_MODELS_URL})." >&2
      return 1
    fi
    echo "Waiting for vLLM... (Ctrl+C to abort)" >&2
    sleep 5
  done
}
