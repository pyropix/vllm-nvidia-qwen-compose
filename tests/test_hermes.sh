#!/usr/bin/env bash
# The Hermes gateway: turning it on and off, its managed config and password,
# and how start, stop and status treat it.
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

GATEWAY="hermes-gateway"

password_line() { grep '^HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=' "${SANDBOX}/.env.hermes"; }

# managed FILTER: query the generated managed config.
managed() { jq -r "$1" "${SANDBOX}/hermes/managed/config.yaml"; }

assert_managed() {
  local actual
  actual="$(managed "$1")"
  [[ "${actual}" == "$2" ]] || fail "managed config $1 is '${actual}', expected '$2'"
}

test_on_starts_gateway_for_running_service() {
  # Not the Selection (nvidia/Qwen-A).
  echo "${SVC_B}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  assert_status 0
  assert_log_contains "--profile ${GATEWAY} pull ${GATEWAY}"
  assert_log_contains "--profile ${GATEWAY} up --detach --no-deps ${GATEWAY}"
  grep -qx 'HERMES_GATEWAY=1' "${SANDBOX}/.env.vllm" || fail "setting not saved"
  assert_managed .model.default "unsloth/Qwen-B"
  assert_managed .model.context_length 1002
  assert_managed .model.base_url "http://$(vllm_addr)/v1"
  assert_managed '.providers.vllm.models["unsloth/Qwen-B"].context_length' 1002
  assert_managed '.webapp | "\(.enabled) \(.host) \(.port)"' "true 0.0.0.0 9120"
  [[ -d "${HOME}/.hermes-vllm" ]] || fail "state directory not created"
}

test_on_without_service_only_saves_setting() {
  run_script hermes on
  assert_status 0
  grep -qx 'HERMES_GATEWAY=1' "${SANDBOX}/.env.vllm" || fail "setting not saved"
  assert_out_contains "next start"
  assert_log_lacks "up --detach"
}

test_on_creates_password_once() {
  run_script hermes on
  local password
  password="$(password_line)"
  password="${password#*=}"
  [[ "${#password}" -ge 24 ]] || fail "weak password '${password}'"
  assert_out_contains "${password}"
  grep -qx 'HERMES_DASHBOARD_BASIC_AUTH_USERNAME=admin' "${SANDBOX}/.env.hermes" || fail "no user name"
  [[ "$(stat -c %a "${SANDBOX}/.env.hermes")" == 600 ]] || fail "password file is readable by others"
  ! grep -q "${password}" "${SANDBOX}/.env.vllm" || fail "password in .env.vllm"
  assert_log_lacks "${password}"
  run_script hermes on
  assert_out_lacks "${password}"
  [[ "$(password_line)" == *"=${password}" ]] || fail "password changed"
}

test_on_fills_an_empty_password_and_keeps_the_rest() {
  printf 'HERMES_DASHBOARD_BASIC_AUTH_USERNAME=me\nHERMES_DASHBOARD_BASIC_AUTH_PASSWORD=' >"${SANDBOX}/.env.hermes"
  run_script hermes on
  assert_status 0
  [[ "$(password_line)" == *=?* ]] || fail "password still empty"
  [[ "$(grep -c USERNAME "${SANDBOX}/.env.hermes")" == 1 ]] || fail "user name overwritten"
  assert_out_contains "user me"
  [[ "$(stat -c %a "${SANDBOX}/.env.hermes")" == 600 ]] || fail "password file is readable by others"
}

# Compose recreates a container only when its own definition changes.
test_changed_model_changes_the_container_definition() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  run_script hermes on
  echo "${SVC_B}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  local revisions
  mapfile -t revisions < <(grep -A2 -- "up --detach --no-deps ${GATEWAY}" "${STUB_LOG}" | sed -n 's/^docker-env HERMES_CONFIG_REVISION=//p')
  [[ "${#revisions[@]}" == 3 && -n "${revisions[0]}" ]] || fail "no revision passed: ${revisions[*]}"
  [[ "${revisions[0]}" == "${revisions[1]}" ]] || fail "revision changed without a model change"
  [[ "${revisions[0]}" != "${revisions[2]}" ]] || fail "revision unchanged after a model change"
}

test_on_refuses_unlisted_service() {
  echo "vllm-unlisted" >"${STUB_DOCKER_PS}"
  run_script hermes on
  assert_status 1
  assert_out_contains "vllm-unlisted"
  assert_log_lacks "up --detach"
  ! grep -q 'HERMES_GATEWAY=1' "${SANDBOX}/.env.vllm" || fail "setting saved"
}

test_on_fails_when_docker_fails() {
  export STUB_DOCKER_FAIL=" ps "
  run_script hermes on
  [[ "${STATUS}" != 0 ]] || fail "succeeded without knowing what runs"
  ! grep -q 'HERMES_GATEWAY=1' "${SANDBOX}/.env.vllm" || fail "setting saved"
}

test_on_stops_after_failed_pull() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  export STUB_DOCKER_FAIL=" pull"
  run_script hermes on
  [[ "${STATUS}" != 0 ]] || fail "succeeded after a failed pull"
  assert_log_lacks "up --detach"
}

test_off_removes_container_and_keeps_password_and_state() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  touch "${HOME}/.hermes-vllm/state.db"
  local before
  before="$(password_line)"
  run_script hermes off
  assert_status 0
  assert_log_contains "--profile ${GATEWAY} rm --stop --force ${GATEWAY}"
  grep -qx 'HERMES_GATEWAY=' "${SANDBOX}/.env.vllm" || fail "setting not cleared"
  [[ "$(password_line)" == "${before}" ]] || fail "password changed"
  [[ -e "${HOME}/.hermes-vllm/state.db" ]] || fail "state removed"
}

test_reasoning_levels_follow_the_thinking_level_map() {
  jq 'map(if .id == "unsloth/Qwen-B" then .thinkingLevelMap = {"off": "none", "minimal": null, "medium": null, "xhigh": "xhigh"} else . end)' \
    "${SANDBOX}/models.json" >"${SANDBOX}/m.json"
  mv "${SANDBOX}/m.json" "${SANDBOX}/models.json"
  echo "${SVC_B}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  assert_status 0
  assert_managed '.providers.vllm.models["unsloth/Qwen-B"].reasoning_efforts | join(" ")' "low high xhigh"
  # Per Model ID, so that other providers keep their own default.
  assert_managed '.agent.reasoning_overrides | to_entries | map("\(.key)=\(.value)") | join(" ")' "unsloth/Qwen-B=high"
  assert_managed '.agent | has("reasoning_effort")' false
}

test_no_reasoning_levels_without_a_map() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  assert_status 0
  assert_managed '.providers.vllm.models["nvidia/Qwen-A"] | has("reasoning_efforts")' false
  assert_managed '.agent.reasoning_overrides["nvidia/Qwen-A"]' high
}

test_unknown_subcommand() {
  run_script hermes bogus
  assert_status 1
  assert_out_contains "hermes on|off"
}

test_gateway_is_not_a_service() {
  echo "${GATEWAY}" >"${STUB_DOCKER_PS}"
  run_script status
  assert_out_contains "none running"
  fake_complete_download
  run_script start
  assert_status 0
  assert_log_lacks "rm --stop"
}

# The real compose file: no password file needed, nothing but the state and the
# read-only managed config mounted, and the other API not on the network.
test_compose_entry() {
  local entry
  entry="$(sed -n "/^  ${GATEWAY}:/,/^  [a-z]/p" "${REPO_DIR}/docker-compose.yml")"
  [[ "${entry}" == *"required: false"* ]] || fail "password file is required"
  [[ "${entry}" == *"hermes-agent:v"* ]] || fail "image is not pinned"
  [[ "${entry}" == *"API_SERVER_HOST: 127.0.0.1"* ]] || fail "separate API may be on the network"
  [[ "$(grep -cE '^      - [~.]/' <<<"${entry}")" == 2 ]] || fail "unexpected mounts: ${entry}"
  [[ "${entry}" != *docker.sock* ]] || fail "Docker socket mounted"
}

run_tests
