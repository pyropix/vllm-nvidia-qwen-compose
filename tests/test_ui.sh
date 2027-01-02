#!/usr/bin/env bash
# UI: the select and main menus, driven through stdin.
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

assert_env() {
  grep -qx "$1" "${SANDBOX}/.env.vllm" || fail ".env.vllm lacks '$1'. Env: $(cat "${SANDBOX}/.env.vllm")"
}

# Context window the sandbox registry gives Model ID $1.
fixture_context() {
  jq -r --arg id "$1" '.[] | select(.id == $id) | .context' "${SANDBOX}/models.json"
}

# Sandbox registry entries, in menu order: Qwen-A, Qwen-A:fast, Qwen-B, Qwen-C.
test_select_model_without_variant() {
  select_model nvidia/Qwen-A
  run_script --stdin $'3\n' select
  assert_status 0
  assert_env "MODEL_ID=unsloth/Qwen-B"
  assert_env "MODEL_VARIANT="
  assert_env "DRAFT_MODEL_ID="
  assert_env "MAX_MODEL_LEN=$(fixture_context unsloth/Qwen-B)"
}

test_select_model_with_variant() {
  select_model unsloth/Qwen-B
  run_script --stdin $'2\n' select
  assert_status 0
  assert_env "MODEL_ID=nvidia/Qwen-A"
  assert_env "MODEL_VARIANT=fast"
  assert_env "DRAFT_MODEL_ID=z-lab/Draft-A"
  assert_env "MAX_MODEL_LEN=$(fixture_context nvidia/Qwen-A)"
}

test_select_invalid_choice_reprompts() {
  run_script --stdin $'9\nx\n4\n' select
  assert_status 0
  assert_out_contains "Invalid selection. Enter a number between 1 and 4."
  [[ "$(grep -c 'Invalid selection' <<<"${OUT}")" == 2 ]] || fail "expected 2 invalid prompts. Output: ${OUT}"
  assert_env "MODEL_ID=unsloth/Qwen-C"
}

test_select_eof_fails_and_keeps_env() {
  select_model nvidia/Qwen-A
  local before
  before="$(cat "${SANDBOX}/.env.vllm")"
  run_script --timeout 10 select
  [[ "${STATUS}" != 0 ]] || fail "expected non-zero exit on end of input. Output: ${OUT}"
  assert_out_contains "No model selected"
  [[ "${OUT}" != *"unbound variable"* ]] || fail "crashed on unbound variable. Output: ${OUT}"
  [[ "$(cat "${SANDBOX}/.env.vllm")" == "${before}" ]] || fail ".env.vllm changed. Env: $(cat "${SANDBOX}/.env.vllm")"
}

test_select_invalid_then_eof_fails_and_keeps_env() {
  select_model nvidia/Qwen-A
  local before
  before="$(cat "${SANDBOX}/.env.vllm")"
  run_script --stdin $'99\n' --timeout 10 select
  [[ "${STATUS}" != 0 ]] || fail "expected non-zero exit on end of input. Output: ${OUT}"
  assert_out_contains "Invalid selection"
  assert_out_contains "No model selected"
  [[ "$(cat "${SANDBOX}/.env.vllm")" == "${before}" ]] || fail ".env.vllm changed. Env: $(cat "${SANDBOX}/.env.vllm")"
}

test_menu_eof_exits_zero() {
  run_script --timeout 10
  assert_status 0
}

test_menu_eof_after_choice_exits_zero() {
  run_script --stdin $'99\n' --timeout 10
  assert_status 0
  assert_out_contains "Unknown choice: 99"
}

test_menu_eof_in_select_model_exits_zero() {
  run_script --stdin $'m\n' --timeout 10
  assert_status 0
  assert_out_contains "No model selected"
}

test_menu_quits_with_q() {
  run_script --stdin $'q\n'
  assert_status 0
  assert_out_contains "q) quit"
  assert_log_lacks "rm --stop"
}

test_menu_invalid_choice() {
  run_script --stdin $'99\nq\n'
  assert_status 0
  assert_out_contains "Unknown choice: 99"
}

test_menu_stop_routes_to_cmd_stop() {
  run_script --stdin $'t\nq\n'
  assert_status 0
  assert_log_contains "--profile ${SVC_A} rm --stop --force ${SVC_A}"
  assert_log_lacks "down --remove-orphans"
}

test_menu_select_routes_to_cmd_select() {
  run_script --stdin $'m\n3\nq\n'
  assert_status 0
  assert_out_contains "Select the model to download and serve"
  assert_env "MODEL_ID=unsloth/Qwen-B"
}

test_select_cancel_keeps_env() {
  local before
  before="$(cat "${SANDBOX}/.env.vllm")"
  run_script --stdin $'q\n' select
  assert_status 1
  assert_out_contains "Cancelled"
  [[ "$(cat "${SANDBOX}/.env.vllm")" == "${before}" ]] || fail ".env.vllm changed"
}

test_select_marks_selected_running_and_incomplete() {
  fake_complete_download
  echo "${SVC_A_FAST}" >"${STUB_DOCKER_PS}"
  run_script --stdin $'q\n' select
  grep -qE '1\) nvidia/Qwen-A +1001 +complete  <- selected$' <<<"${OUT}" || fail "selected not marked. Output: ${OUT}"
  grep -qE '2\) nvidia/Qwen-A:fast +1001 +complete  <- running$' <<<"${OUT}" || fail "running not marked. Output: ${OUT}"
  grep -qE '3\) unsloth/Qwen-B +1002 +incomplete$' <<<"${OUT}" || fail "incomplete not shown. Output: ${OUT}"
}

test_menu_when_stopped_offers_start() {
  fake_complete_download
  run_script --stdin $'q\n'
  assert_out_contains "stopped"
  assert_out_contains "s) start"
  assert_out_lacks "t) stop"
  assert_out_lacks "d) download"
}

test_menu_when_incomplete_offers_download_not_start() {
  run_script --stdin $'q\n'
  assert_out_contains "d) download"
  assert_out_lacks "s) start"
}

test_menu_when_ready_offers_stop_and_pi() {
  fake_complete_download
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  run_script --stdin $'q\n'
  assert_out_contains "ready  nvidia/Qwen-A"
  assert_out_contains "t) stop"
  assert_out_contains "p) pi agent"
  assert_out_lacks "s) start"
}

test_menu_when_starting_offers_wait() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  export STUB_CURL_FAIL=1
  run_script --stdin $'q\n'
  assert_out_contains "starting  nvidia/Qwen-A"
  assert_out_contains "w) wait until ready"
}

test_menu_when_other_model_runs_offers_switch() {
  fake_complete_download
  echo "${SVC_B}" >"${STUB_DOCKER_PS}"
  run_script --stdin $'q\n'
  assert_out_contains "ready  unsloth/Qwen-B"
  assert_out_contains "Selected: nvidia/Qwen-A"
  assert_out_contains "s) switch to selected"
  assert_out_lacks "p) pi agent"
}

test_menu_reports_docker_failure() {
  fake_complete_download
  export STUB_DOCKER_FAIL=" ps "
  run_script --stdin $'q\n'
  assert_status 0
  assert_out_contains "state unknown"
  assert_out_lacks "s) start"
}

test_menu_without_selection() {
  sed -i 's|^MODEL_ID=.*|MODEL_ID=|' "${SANDBOX}/.env.vllm"
  run_script --stdin $'q\n'
  assert_status 0
  assert_out_contains "No model selected yet"
}

# An action that exits (start without a Download) leaves the menu open.
test_menu_survives_exiting_action() {
  run_script --stdin $'s\n?\nq\n'
  assert_status 0
  assert_out_contains "is not fully downloaded"
  assert_out_contains "Unknown choice: ?"
}

# A failed step ends the action: no container start after a failed pull.
test_menu_action_stops_at_first_failure() {
  fake_complete_download
  export STUB_DOCKER_FAIL=" pull"
  run_script --stdin $'s\n?\nq\n'
  assert_status 0
  assert_log_contains " pull"
  assert_log_lacks "up --detach"
  assert_out_contains "Unknown choice: ?"
}

test_maintenance_action_stops_at_first_failure() {
  export STUB_DOCKER_FAIL="down --volumes"
  run_script --stdin $'x\nr\ny\nb\nq\n'
  assert_status 0
  assert_log_contains "down --volumes"
  assert_out_lacks "Metrics history deleted"
}

test_maintenance_stop_all_and_link() {
  run_script --stdin $'x\na\nc\nb\nq\n'
  assert_status 0
  assert_log_contains "down --remove-orphans"
  [[ -L "${HOME}/.local/bin/vllm-serve" ]] || fail "symlink not created"
  assert_out_contains "remove 'vllm-serve' command"
}

test_maintenance_eof_exits_zero() {
  run_script --stdin $'x\n' --timeout 10
  assert_status 0
}

test_piped_output_has_no_colour_codes() {
  run_script status
  assert_out_lacks $'\e['
}

# turn_on_gateway: the saved setting only, as the menu reads it.
turn_on_gateway() { echo 'HERMES_GATEWAY=1' >>"${SANDBOX}/.env.vllm"; }

test_menu_offers_gateway_on_when_off() {
  run_script --stdin $'x\nb\nq\n'
  assert_out_contains "g) turn on"
  assert_out_lacks "o) turn off"
  assert_out_lacks ":9120"
  assert_out_contains "a) stop vLLM and monitoring"$'\n'
}

test_menu_shows_running_gateway() {
  turn_on_gateway
  echo hermes-gateway >"${STUB_DOCKER_PS}"
  run_script --stdin $'x\nb\nq\n'
  assert_out_contains "Hermes  running  http://"
  assert_out_contains "o) turn off"
  assert_out_contains "h) logs"
  assert_out_lacks "g) turn on"
  assert_out_contains "a) stop vLLM, monitoring and the Hermes gateway"
}

test_menu_shows_gateway_not_answering() {
  turn_on_gateway
  echo hermes-gateway >"${STUB_DOCKER_PS}"
  export STUB_CURL_FAIL=1
  run_script --stdin $'q\n'
  assert_out_contains "Hermes  not answering"
}

# A gateway that failed to start can be started from the menu.
test_menu_offers_start_of_missing_gateway() {
  turn_on_gateway
  run_script --stdin $'q\n'
  assert_out_contains "on, but not running"
  assert_out_contains "g) start"
  assert_out_contains "o) turn off"
}

test_menu_gateway_actions_return_to_menu() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  export STUB_DOCKER_FAIL=" pull"
  run_script --stdin $'g\nh\no\n?\nq\n'
  assert_status 0
  assert_log_contains "pull hermes-gateway"
  assert_log_contains "logs hermes-gateway hermes-proxy --follow"
  assert_log_contains "rm --stop --force hermes-gateway"
  assert_out_contains "Unknown choice: ?"
}

run_tests
