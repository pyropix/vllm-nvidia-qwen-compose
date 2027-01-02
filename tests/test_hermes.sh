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
  local addr
  addr="$(vllm_addr)"
  assert_managed .model.base_url "http://vllm:${addr##*:}/v1"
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

# turn_on_gateway: as after an earlier 'hermes on', with a fresh log.
turn_on_gateway() {
  run_script hermes on
  : >"${STUB_LOG}"
}

test_start_includes_gateway_when_on() {
  fake_complete_download
  turn_on_gateway
  run_script start
  assert_status 0
  assert_log_contains "--profile ${SVC_A} up --detach"
  assert_log_contains "--profile ${GATEWAY} up --detach --no-deps ${GATEWAY}"
  assert_managed .model.default "nvidia/Qwen-A"
}

test_start_leaves_gateway_alone_when_off() {
  fake_complete_download
  run_script start
  assert_status 0
  assert_log_lacks "${GATEWAY}"
}

test_start_refuses_without_password() {
  fake_complete_download
  turn_on_gateway
  rm "${SANDBOX}/.env.hermes"
  run_script start
  assert_status 1
  assert_out_contains "hermes on"
  assert_log_lacks "docker"
}

test_start_survives_gateway_failure() {
  fake_complete_download
  turn_on_gateway
  local step
  for step in " pull ${GATEWAY}" " up --detach --no-deps"; do
    : >"${STUB_LOG}"
    export STUB_DOCKER_FAIL="${step}"
    run_script start
    assert_status 0
    assert_out_contains "Warning: the Hermes gateway did not start"
    assert_log_contains "--profile ${SVC_A} up --detach"
  done
}

test_stop_keeps_gateway_and_stop_all_removes_it() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  turn_on_gateway
  run_script stop
  assert_status 0
  assert_log_lacks "${GATEWAY}"
  # Also one that was turned off behind the script's back.
  sed -i '/^HERMES_GATEWAY=/d' "${SANDBOX}/.env.vllm"
  run_script stop --all
  assert_status 0
  assert_log_contains "--profile ${GATEWAY} --profile ${SVC_A} down --remove-orphans"
}

# It deletes metrics only; a profile of '*' would take the gateway down.
test_reset_metrics_keeps_gateway() {
  turn_on_gateway
  run_script reset-metrics --yes
  assert_status 0
  assert_log_contains "down --volumes"
  assert_log_lacks "--profile * down"
}

# The value of a status row, e.g. "Gateway".
status_value() { sed -n "s/^  $1 *//p" <<<"${OUT}"; }

assert_gateway_status() {
  [[ "$(status_value Gateway)" == "$1" ]] || fail "gateway status is '$(status_value Gateway)', expected '$1'"
}

test_status_gateway_off() {
  run_script status
  assert_status 0
  assert_gateway_status "off"
  assert_log_lacks "9120"
  assert_out_lacks ":9120"
}

test_status_gateway_running() {
  turn_on_gateway
  echo "${GATEWAY}" >"${STUB_DOCKER_PS}"
  run_script status
  assert_status 0
  assert_gateway_status "running"
  assert_log_contains "localhost:9120/api/health"
  [[ "$(status_value URL)" =~ ^http://[^/:]+:9120$ ]] || fail "no URL: ${OUT}"
  [[ "$(status_value URL)" != *localhost* ]] || fail "URL is not for the LAN"
  assert_out_lacks "$(password_line | cut -d= -f2)"
}

test_status_gateway_not_answering() {
  turn_on_gateway
  echo "${GATEWAY}" >"${STUB_DOCKER_PS}"
  export STUB_CURL_FAIL=1
  run_script status
  assert_status 0
  assert_gateway_status "not answering (still starting?)"
}

test_status_gateway_on_without_container() {
  turn_on_gateway
  run_script status
  assert_status 0
  assert_gateway_status "on, but not running"
}

test_status_gateway_unknown_when_docker_fails() {
  turn_on_gateway
  export STUB_DOCKER_FAIL=" ps "
  run_script status
  assert_status 0
  assert_gateway_status "unknown (docker compose failed)"
}

test_hermes_logs_follows_gateway() {
  echo "gateway says hi" >"${STUB_DOCKER_LOGS}"
  run_script hermes logs
  assert_status 0
  assert_log_contains "logs ${GATEWAY} hermes-proxy --follow"
  assert_out_contains "gateway says hi"
}

# Compose reads '' and "" as empty.
test_start_refuses_empty_or_incomplete_sign_in() {
  fake_complete_download
  turn_on_gateway
  local sign_in
  for sign_in in $'USERNAME=a\nPASSWORD=\'\'' $'USERNAME=a\nPASSWORD=""' $'PASSWORD=x' $'USERNAME=\nPASSWORD=x'; do
    # shellcheck disable=SC2001 # prefixes every line
    sed 's/^/HERMES_DASHBOARD_BASIC_AUTH_/' <<<"${sign_in}" >"${SANDBOX}/.env.hermes"
    run_script start
    assert_status 1
  done
  assert_log_lacks "docker"
}

test_on_repairs_sign_in_file() {
  echo "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD='my own'" >"${SANDBOX}/.env.hermes"
  chmod 644 "${SANDBOX}/.env.hermes"
  run_script hermes on
  assert_status 0
  [[ "$(password_line)" == *"='my own'" ]] || fail "password changed"
  grep -qx 'HERMES_DASHBOARD_BASIC_AUTH_USERNAME=admin' "${SANDBOX}/.env.hermes" || fail "no user name"
  [[ "$(stat -c %a "${SANDBOX}/.env.hermes")" == 600 ]] || fail "password file is readable by others"
  assert_out_lacks "my own"
}

# After a plain stop the gateway still runs; 'on' has to apply a new password.
test_on_updates_running_gateway_without_service() {
  echo "${SVC_B}" >"${STUB_DOCKER_PS}"
  turn_on_gateway
  echo "${GATEWAY}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  assert_status 0
  assert_log_contains "up --detach --no-deps ${GATEWAY}"
  assert_managed .model.default "unsloth/Qwen-B"
  assert_out_lacks "next start"
}

test_failed_off_keeps_gateway_on() {
  turn_on_gateway
  export STUB_DOCKER_FAIL="rm --stop"
  run_script hermes off
  [[ "${STATUS}" != 0 ]] || fail "succeeded although the container stays"
  grep -qx 'HERMES_GATEWAY=1' "${SANDBOX}/.env.vllm" || fail "setting cleared"
}

test_stop_all_works_without_selection() {
  turn_on_gateway
  sed -i 's|^MODEL_ID=.*|MODEL_ID=|' "${SANDBOX}/.env.vllm"
  run_script stop --all
  assert_status 0
  assert_log_contains "--profile ${GATEWAY} down --remove-orphans"
}

# Hermes would apply a default model's image support to other providers too.
test_image_support_is_per_model() {
  echo "${SVC_B}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  assert_managed '.model | has("supports_vision")' false
  assert_managed '.providers.vllm.models["unsloth/Qwen-B"].supports_vision' true
}

test_unknown_subcommand() {
  run_script hermes bogus
  assert_status 1
  assert_out_contains "hermes on|off|logs"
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

# ADR 0007: the agent's commands may be an attacker's.
test_compose_isolates_the_gateway() {
  local entry proxy relay
  entry="$(compose_block "${GATEWAY}")"
  grep -qxF '    networks: [internal, hermes]' <<<"${entry}" || fail "unexpected networks"
  ! grep -qE '^    (network_mode|ports|extra_hosts|privileged|devices):' <<<"${entry}" || fail "extra access: ${entry}"
  grep -qxF '    cap_drop: [ALL]' <<<"${entry}" || fail "keeps its capabilities"
  grep -qxF '    cap_add: [CHOWN, DAC_OVERRIDE, FOWNER, SETGID, SETUID]' <<<"${entry}" || fail "unexpected capabilities"
  grep -qxF '    security_opt: [no-new-privileges]' <<<"${entry}" || fail "may gain privileges"
  grep -qxF '          pids: 512' <<<"${entry}" || fail "no process limit"
  proxy="$(compose_block hermes-proxy)"
  [[ "${proxy}" =~ image:\ ubuntu/squid:[^@]+@sha256:[0-9a-f]{64} ]] || fail "proxy image is not pinned"
  relay="$(compose_block hermes-relay)"
  for entry in "${proxy}" "${relay}"; do
    # Not "internal": vLLM could use the proxy.
    grep -qxF '    networks: [hermes, edge]' <<<"${entry}" || fail "unexpected networks: ${entry}"
    grep -qxF '    profiles: [hermes-gateway]' <<<"${entry}" || fail "runs without the gateway: ${entry}"
  done
  # The relay's port: test_hermes_port_copies_match.
  [[ -z "$(compose_ports hermes-proxy)" ]] || fail "proxy is published"
  grep -qxF '      HTTPS_PROXY: *hermes-proxy' <<<"$(compose_block "${GATEWAY}")" || fail "proxy not set"
}

# Looking up a domain before refusing it would let the lookup carry data out.
test_proxy_checks_the_allowlist_before_any_lookup() {
  local rules range
  for range in 10.0.0.0/8 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 fc00::/7 fe80::/10; do
    grep -q "^acl private dst .*${range}" "${REPO_DIR}/hermes-proxy/squid.conf" || fail "${range} is not private"
  done
  grep -qxF 'acl https port 443' "${REPO_DIR}/hermes-proxy/squid.conf" || fail "other ports allowed"
  grep -qF 'acl allowlist dstdomain -n ' "${REPO_DIR}/hermes-proxy/squid.conf" || fail "looks up addresses"
  rules="$(grep '^http_access' "${REPO_DIR}/hermes-proxy/squid.conf")"
  [[ "${rules}" == "http_access deny !CONNECT
http_access deny !https
http_access deny !allowlist
http_access deny private
http_access allow all" ]] || fail "unexpected rules: ${rules}"
}

test_allowlist_starts_empty() {
  ! grep -vE '^#' "${REPO_DIR}/hermes-proxy/allowlist.example" || fail "example allows domains"
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  assert_status 0
  cmp -s "${SANDBOX}/hermes-proxy/allowlist" "${SANDBOX}/hermes-proxy/allowlist.example" || fail "Allowlist not created"
  # Also after a umask that hides new files from the proxy's user.
  rm "${SANDBOX}/hermes-proxy/allowlist"
  ( umask 077; run_script hermes on )
  [[ "$(stat -c %a "${SANDBOX}/hermes-proxy/allowlist")" == *4 ]] || fail "proxy can't read the Allowlist"
}

test_changed_allowlist_changes_the_proxy_definition() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  run_script hermes on
  printf '\n# mine\n.example.com\napi.example.org\n' >>"${SANDBOX}/hermes-proxy/allowlist"
  run_script hermes on
  assert_status 0
  grep -qx 'api.example.org' "${SANDBOX}/hermes-proxy/allowlist" || fail "Allowlist overwritten"
  local revisions
  mapfile -t revisions < <(grep -A3 -- "up --detach --no-deps" "${STUB_LOG}" | sed -n 's/^docker-env HERMES_PROXY_REVISION=//p')
  [[ "${#revisions[@]}" == 2 && -n "${revisions[0]}" ]] || fail "no revision passed: ${revisions[*]}"
  [[ "${revisions[0]}" != "${revisions[1]}" ]] || fail "revision unchanged"
}

test_allowlist_refuses_what_is_not_a_domain() {
  echo "${SVC_A}" >"${STUB_DOCKER_PS}"
  local entry
  for entry in https://example.com example.com/path '*.example.com' 192.168.1.1 example.com:443 localhost; do
    : >"${STUB_LOG}"
    echo "${entry}" >"${SANDBOX}/hermes-proxy/allowlist"
    run_script hermes on
    assert_status 1
    assert_out_contains "not a domain"
    assert_out_contains "${entry}"
    assert_log_lacks "up --detach"
  done
}

test_off_removes_relay_and_proxy() {
  turn_on_gateway
  run_script hermes off
  assert_status 0
  assert_log_contains "rm --stop --force hermes-gateway hermes-relay hermes-proxy"
}

run_tests
