#!/usr/bin/env bash
# The real compose file keeps vLLM off the host, the LAN and the internet
# (ADR 0007), and the script treats the relay as part of the environment.
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

COMPOSE="${REPO_DIR}/docker-compose.yml"

# compose_block NAME: print a top-level x-/service/network entry with its body.
compose_block() {
  awk -v name="$1" '
    match($0, /^ */) { indent = RLENGTH }
    found && NF && indent <= depth { exit }
    !found && $0 ~ "^ *" name ":" { found = 1; depth = indent }
    found' "${COMPOSE}"
}

test_services_are_only_on_the_internal_network() {
  local defaults svc entry services
  defaults="$(compose_block x-defaults)"
  [[ "${defaults}" == *$'\n  networks:\n    internal:\n      aliases: [vllm]\n'* ]] || fail "defaults lack the network"
  [[ "${defaults}" != *network_mode* ]] || fail "defaults use network_mode"
  mapfile -t services < <(grep -oE '^  vllm-[^:]+' "${COMPOSE}")
  (( ${#services[@]} > 0 )) || fail "no services found"
  for svc in "${services[@]}"; do
    entry="$(compose_block "${svc#  }")"
    [[ "${entry}" == *"<<: *defaults"* ]] || fail "${svc} doesn't use the defaults"
    ! grep -qE '^    (networks|network_mode|ports|extra_hosts):' <<<"${entry}" || fail "${svc} changes its network"
  done
}

test_internal_network_has_no_way_out() {
  local network
  network="$(sed -n '/^networks:/,/^[^ ]/p' "${COMPOSE}" | sed -n '/^  internal:/,/^  [a-z]/p')"
  grep -qxF '    internal: true' <<<"${network}" || fail "not internal: ${network}"
  grep -qF 'gateway_mode_ipv4: isolated' <<<"${network}" || fail "host still reachable: ${network}"
}

# Without internet access a Service must not ask Hugging Face, and offline
# vLLM would otherwise report a path as the Model ID.
test_services_run_offline_under_their_model_id() {
  local services names
  compose_block x-defaults | grep -qxF '    HF_HUB_OFFLINE: "1"' || fail "defaults are not offline"
  services="$(grep -cE '^  vllm-[^:]+:' "${COMPOSE}")"
  # shellcheck disable=SC2016 # matches the literal ${MODEL_ID}
  names="$(grep -cF -- '--served-model-name ${MODEL_ID}' "${COMPOSE}")"
  [[ "${services}" == "${names}" ]] || fail "${names} of ${services} services set --served-model-name"
}

test_relay_is_local_and_pinned() {
  local relay ports
  relay="$(compose_block relay)"
  [[ "${relay}" =~ image:\ haproxy:[0-9.]+-alpine@sha256:[0-9a-f]{64} ]] || fail "image is not pinned"
  [[ "${relay}" != *profiles:* ]] || fail "relay doesn't start with every Service"
  ports="$(grep -oE '^      - [0-9.:]+$' <<<"${relay}")"
  [[ "${ports}" == "      - 127.0.0.1:8000:8000" ]] || fail "unexpected ports: ${ports}"
}

test_relay_is_not_a_service() {
  echo relay >"${STUB_DOCKER_PS}"
  run_script status
  assert_status 0
  assert_out_contains "none running"
  fake_complete_download
  run_script start
  assert_status 0
  assert_log_lacks "rm --stop"
}

run_tests
