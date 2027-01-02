# shellcheck shell=bash
# UI module: the model picker, the main menu and the usage text.
# Sourced by vllm-serve.sh.
require_defined ENV_FILE VLLM_ADDR load_env set_env_var link_path || return 1
require_defined registry_load registry_parse_entry registry_draft registry_context || return 1
require_defined download_state query_models running_service || return 1
require_defined format_tokens service_entry selected_entry print_model_choices || return 1
require_defined term_paint term_menu_row term_read_choice term_run || return 1
require_defined hermes_state hermes_state_text hermes_url cmd_hermes || return 1
require_defined cmd_status cmd_download cmd_start cmd_logs cmd_ready cmd_stop || return 1
require_defined cmd_reset_metrics cmd_pi cmd_link cmd_unlink || return 1

cmd_select() {
  load_env
  registry_load
  echo ""
  term_paint bold "Select the model to download and serve"
  echo ""
  echo ""
  local entry="" model_id variant draft context
  # shellcheck disable=SC2154 # models is filled by registry_load
  local count="${#models[@]}"
  print_model_choices "${models[@]}"
  echo ""
  while [[ -z "${entry}" ]]; do
    if ! term_read_choice "Number (1-${count}), or q to cancel: "; then
      echo "Error: No model selected (end of input); ${ENV_FILE} unchanged." >&2
      return 1
    fi
    if [[ "${REPLY,,}" == q ]]; then
      echo "Cancelled; selection unchanged."
      return 1
    fi
    # At most 3 digits, and 10# so that "08" is not read as octal.
    if [[ "${REPLY}" =~ ^[0-9]{1,3}$ ]] && (( 10#${REPLY} >= 1 && 10#${REPLY} <= count )); then
      entry="${models[10#${REPLY} - 1]}"
    else
      echo "Invalid selection. Enter a number between 1 and ${count}."
    fi
  done
  registry_parse_entry "${entry}"
  model_id="${ENTRY_MODEL_ID}"
  variant="${ENTRY_VARIANT}"
  draft="$(registry_draft "${model_id}")"
  context="$(registry_context "${model_id}")"
  set_env_var MODEL_ID "${model_id}"
  set_env_var MODEL_VARIANT "${variant}"
  set_env_var DRAFT_MODEL_ID "${draft}"
  set_env_var MAX_MODEL_LEN "${context}"
  echo "Selected ${entry} (context $(format_tokens "${context}")${draft:+, Draft model ${draft}})."
}

usage() {
  local name
  name="$(basename "$0")"
  cat <<USAGE
Usage: ${name} [command]

Run without a command for an interactive menu.

$(term_paint bold "Serve")
  start          Pull the image and start the selected model (replaces a running one)
  stop           Stop vLLM; Prometheus, Grafana and the Hermes gateway keep running
                   --all   stop them too (metrics history and sessions are kept)
  ready          Check whether vLLM answers requests
                   --wait  poll until it does
                 (result on stdout, progress and "not ready" on stderr)
  logs           Follow the container logs
  pi             Launch the pi agent on the local vLLM server

$(term_paint bold "Model")
  select         Pick the model to serve (saved in .env.vllm)
  download       Download the selected model (and its Draft model)
  status         Show what is running, selected and downloaded

$(term_paint bold "Hermes gateway") (for Hermes Desktop, off by default)
  hermes on      Turn it on, or apply a changed password or Allowlist
  hermes off     Turn it off; its sessions and password are kept
  hermes logs    Follow its logs, with the internet domains it was refused

$(term_paint bold "Maintenance")
  reset-metrics  Delete all metrics history (refused while vLLM runs)
                   --yes   skip the confirmation
  link           Make 'vllm-serve' available in ~/.local/bin
  unlink         Remove it again
  help           Show this help (also --help, -h)

$(term_paint bold "Typical first use")
  ${name} select && ${name} download && ${name} start && ${name} ready --wait
USAGE
}

# Print the menu header and the choices that apply to the current state.
print_menu() {
  local selected running entry="" ready="" complete="" unknown=""
  local serve=() model=(m "change model")
  selected="$(selected_entry)"
  running="$(running_service)" || unknown=1
  [[ -z "${running}" ]] || entry="$(service_entry "${running}")"
  [[ -z "${running}" ]] || ! query_models >/dev/null || ready=1
  if [[ -n "${MODEL_ID:-}" ]]; then
    if [[ "$(download_state "${MODEL_ID}")" == complete ]]; then
      complete=1
    else
      model+=(d "download selected model")
    fi
  fi

  echo ""
  term_paint bold "vLLM"
  if [[ -n "${ready}" ]]; then
    echo "  $(term_paint good "● ready")  ${entry}  $(term_paint dim "http://${VLLM_ADDR}/v1")"
  elif [[ -n "${running}" ]]; then
    echo "  $(term_paint warn "● starting")  ${entry}"
  elif [[ -n "${unknown}" ]]; then
    echo "  $(term_paint warn "? state unknown: Docker did not answer")"
  else
    echo "  $(term_paint dim "○ stopped")"
  fi
  if [[ -z "${selected}" ]]; then
    echo "      No model selected yet: choose one with m."
  elif [[ "${entry}" != "${selected}" ]]; then
    echo "      Selected: ${selected}$([[ -n "${complete}" ]] || term_paint warn "  (not fully downloaded)")"
  fi
  local gateway gateway_style=warn hermes=()
  gateway="$(hermes_state)"
  if [[ "${gateway}" == off ]]; then
    hermes=(g "turn on")
  else
    [[ "${gateway}" != running ]] || gateway_style=good
    echo "$(term_paint bold "Hermes")  $(term_paint "${gateway_style}" "$(hermes_state_text "${gateway}")")  $(term_paint dim "$(hermes_url)")"
    [[ "${gateway}" != stopped ]] || hermes=(g "start")
    hermes+=(o "turn off" h "logs")
  fi
  echo ""

  if [[ -z "${unknown}" && -n "${selected}" && -n "${complete}" && "${entry}" != "${selected}" ]]; then
    if [[ -n "${running}" ]]; then serve+=(s "switch to selected"); else serve+=(s "start"); fi
  fi
  [[ -z "${running}" ]] || serve+=(t "stop")
  [[ -z "${running}" || -n "${ready}" ]] || serve+=(w "wait until ready")
  # Also when stopped: a crashed container still has logs.
  [[ -z "${running}${selected}" ]] || serve+=(l "logs")
  [[ -z "${ready}" || "${entry}" != "${selected}" ]] || serve+=(p "pi agent")
  (( ${#serve[@]} == 0 )) || term_menu_row "Serve" "${serve[@]}"
  term_menu_row "Model" "${model[@]}"
  term_menu_row "Hermes" "${hermes[@]}"
  term_menu_row "More" i "full status" x "maintenance" q "quit"
  echo ""
}

# A choice works even when print_menu left it out; the command then explains
# why it cannot run.
menu() {
  while true; do
    load_env
    print_menu
    term_read_choice "> " || return 0
    case "${REPLY,,}" in
      "")  ;;
      s)   term_run cmd_start ;;
      t)   term_run cmd_stop ;;
      w)   term_run cmd_ready --wait ;;
      l)   echo "Following the logs; Ctrl+C returns to the menu."
           term_run cmd_logs ;;
      p)   term_run cmd_pi ;;
      m)   term_run cmd_select ;;
      d)   term_run cmd_download ;;
      g)   term_run cmd_hermes on ;;
      o)   term_run cmd_hermes off ;;
      h)   echo "Following the logs; Ctrl+C returns to the menu."
           term_run cmd_hermes logs ;;
      i)   term_run cmd_status ;;
      x)   maintenance_menu ;;
      q)   return 0 ;;
      *)   echo "Unknown choice: ${REPLY}" ;;
    esac
  done
}

# Exits at end of input. A failure status would need a || in the caller, which
# would turn errexit off for every action in here (see term_run).
maintenance_menu() {
  local link_text stop_text
  while true; do
    link_text="create 'vllm-serve' command in ~/.local/bin"
    [[ ! -L "$(link_path)" ]] || link_text="remove 'vllm-serve' command from ~/.local/bin"
    load_env
    stop_text="stop vLLM and monitoring"
    [[ -z "${HERMES_GATEWAY:-}" ]] || stop_text="stop vLLM, monitoring and the Hermes gateway"
    echo ""
    term_paint bold "Maintenance"
    echo ""
    echo ""
    term_menu_row "" a "${stop_text}"
    term_menu_row "" r "delete metrics history"
    term_menu_row "" c "${link_text}"
    term_menu_row "" b "back"
    echo ""
    term_read_choice "> " || exit 0
    case "${REPLY,,}" in
      "")   ;;
      a)    term_run cmd_stop --all ;;
      r)    term_run cmd_reset_metrics ;;
      c)    if [[ -L "$(link_path)" ]]; then term_run cmd_unlink; else term_run cmd_link; fi ;;
      b|q)  return 0 ;;
      *)    echo "Unknown choice: ${REPLY}" ;;
    esac
  done
}
