# shellcheck shell=bash
# UI module: the model picker, the main menu and the usage text.
# Sourced by vllm-serve.sh.
require_defined ENV_FILE load_env set_env_var || return 1
require_defined registry_load registry_parse_entry registry_draft registry_context || return 1
require_defined format_tokens print_models_table || return 1
require_defined term_paint term_read_choice || return 1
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
  print_models_table --numbered "${models[@]}"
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
  stop           Stop vLLM; Prometheus and Grafana keep running
                   --all   stop them too (metrics history is kept)
  ready          Check whether vLLM answers requests
                   --wait  poll until it does
  logs           Follow the container logs
  pi             Launch the pi agent on the local vLLM server

$(term_paint bold "Model")
  select         Pick the model to serve (saved in .env.vllm)
  download       Download the selected model (and its Draft model)
  status         Show what is running, selected and downloaded

$(term_paint bold "Maintenance")
  reset-metrics  Delete all metrics history (refused while vLLM runs)
                   --yes   skip the confirmation
  link           Make 'vllm-serve' available in ~/.local/bin
  unlink         Remove it again

$(term_paint bold "Typical first use")
  ${name} select && ${name} download && ${name} start && ${name} ready --wait
USAGE
}

menu() {
  local actions=("show status" "select model" "login & download model" "start vllm" "show logs" "check if vllm is ready" "stop vllm" "stop vllm and monitoring" "reset metrics history" "start pi agent" "create 'vllm-serve' symlink" "remove 'vllm-serve' symlink")
  local action="" eof
  cmd_status
  while true; do
    eof=1
    echo ""
    echo "vLLM management — choose an action:"
    echo "  (type 'q' to quit)"
    select action in "${actions[@]}"; do
      eof=0
      if [[ "${REPLY}" == "q" ]]; then
        return
      fi
      case "${action}" in
        "show status")    cmd_status ;;
        "select model")   cmd_select || true ;;
        "login & download model") cmd_download ;;
        "start vllm")     cmd_start || true ;;
        "show logs")      cmd_logs ;;
        "check if vllm is ready") cmd_ready || true ;;
        "stop vllm")      cmd_stop ;;
        "stop vllm and monitoring") cmd_stop --all ;;
        "reset metrics history") cmd_reset_metrics || true ;;
        "start pi agent") cmd_pi ;;
        "create 'vllm-serve' symlink") cmd_link ;;
        "remove 'vllm-serve' symlink") cmd_unlink ;;
        *)                echo "Invalid selection." ;;
      esac
      break
    done
    # select ends without reading a line when stdin closes.
    if ((eof)); then
      echo ""
      return 0
    fi
  done
}
