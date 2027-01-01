# shellcheck shell=bash
# Readiness and status module: the vLLM URL, the /v1/models ready check,
# running-service detection and status rendering. Sourced by vllm-serve.sh.
require_defined ENV_FILE MODELS_FILE load_env compose download_state || return 1
require_defined registry_load registry_ids registry_draft registry_context registry_lookup_service || return 1
require_defined term_paint || return 1

# host:port vLLM listens on; all variants share it. The shell scripts take it from here.
VLLM_ADDR="localhost:8000"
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

# Print the running vLLM services (one per line).
running_vllm_services() {
  local svc
  while IFS= read -r svc; do
    [[ "${svc}" == vllm-* ]] && echo "${svc}"
  done < <(compose --profile '*' ps --status running --format '{{.Service}}')
  return 0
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

# print_models_table [--numbered] ENTRY...: one aligned row per entry with its
# context window and Download state. --numbered adds the numbers to choose by
# and marks the selected and the running entry.
print_models_table() {
  local numbered="" entry width=5 number=0 state marks running="" selected="" svc
  if [[ "$1" == "--numbered" ]]; then
    numbered=1
    shift
    selected="$(selected_entry)"
    while IFS= read -r svc; do
      [[ -z "${svc}" ]] || running+="$(service_entry "${svc}")"$'\n'
    done <<<"$(running_vllm_services)"
  fi
  for entry in "$@"; do
    (( ${#entry} <= width )) || width=${#entry}
  done
  term_paint dim "$(printf '  %s%-*s  %-7s  %s' "${numbered:+    }" "${width}" "Model" "Context" "Download")"
  echo ""
  for entry in "$@"; do
    number=$((number + 1))
    [[ -z "${numbered}" ]] || printf '  %s ' "$(term_paint key "$(printf '%2d)' "${number}")")"
    [[ -n "${numbered}" ]] || printf '  '
    printf '%-*s  %-7s  ' "${width}" "${entry}" "$(format_tokens "$(registry_context "${entry%%:*}")")"
    state="$(download_state "${entry%%:*}")"
    if [[ "${state}" == complete ]]; then
      term_paint good "${state}"
    elif [[ -n "${numbered}" ]]; then
      term_paint warn "incomplete"
    else
      term_paint warn "${state}"
    fi
    marks=""
    if [[ -n "${numbered}" ]]; then
      [[ "${entry}" != "${selected}" ]] || marks="selected"
      [[ $'\n'"${running}" != *$'\n'"${entry}"$'\n'* ]] || marks+="${marks:+, }running"
    fi
    echo "${marks:+  <- ${marks}}"
  done
}

cmd_status() {
  load_env
  registry_load
  local selected draft="" context="" download="-"
  selected="$(selected_entry)"
  # Draft and Download both come from the registry, not from a possibly stale .env.vllm.
  if [[ -n "${MODEL_ID:-}" ]]; then
    draft="$(registry_draft "${MODEL_ID}")"
    context="$(registry_context "${MODEL_ID}")"
    download="$(download_state "${MODEL_ID}")"
  fi
  echo ""
  term_paint bold "Running"
  echo ""
  local running svc entry
  running="$(running_vllm_services)"
  if [[ -z "${running}" ]]; then
    status_row "Container" "none running"
  else
    while IFS= read -r svc; do
      entry="$(service_entry "${svc}")"
      status_row "Model" "${entry}"
      status_row "Container" "${svc}"
      if [[ "${entry}" == "${selected}" ]]; then
        status_row "Selected" "yes"
      else
        status_row "Selected" "no (differs from selection)"
      fi
    done <<<"${running}"
    # All variants share host port 8000, so one readiness line covers them.
    status_row "Ready" "$(ready_summary)"
    status_row "API" "http://${VLLM_ADDR}/v1"
  fi
  echo ""
  term_paint bold "Selected"
  echo ""
  status_row "Model" "${selected:--}"
  status_row "Draft" "${draft:--}"
  status_row "Context" "$(format_tokens "${context}")"
  status_row "Download" "${download}"
  echo ""
  term_paint bold "Downloads"
  echo ""
  local ids=()
  mapfile -t ids < <(registry_ids)
  print_models_table "${ids[@]}"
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
