#!/usr/bin/env bash
# The real compose file keeps vLLM off the host, the LAN and the internet
# (ADR 0007), and the script treats the relay as part of the environment.
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

COMPOSE="${REPO_DIR}/docker-compose.yml"

test_services_are_only_on_internal_networks() {
  local defaults svc entry services
  defaults="$(compose_block x-defaults)"
  [[ "${defaults}" == *$'\n  networks:\n    internal:\n      aliases: [vllm]\n    metrics:\n      aliases: [vllm]\n  #'* ]] || fail "defaults lack the network"
  grep -qxF '  cap_drop: [NET_RAW]' <<<"${defaults}" || fail "may send raw packets"
  [[ "${defaults}" != *network_mode* ]] || fail "defaults use network_mode"
  mapfile -t services < <(grep -oE '^  vllm-[^:]+' "${COMPOSE}")
  (( ${#services[@]} > 0 )) || fail "no services found"
  for svc in "${services[@]}"; do
    entry="$(compose_block "${svc#  }")"
    [[ "${entry}" == *"<<: *defaults"* ]] || fail "${svc} doesn't use the defaults"
    ! grep -qE '^    (networks|network_mode|ports|extra_hosts):' <<<"${entry}" || fail "${svc} changes its network"
  done
}

test_internal_networks_have_no_way_out() {
  local networks name
  networks="$(sed -n '/^networks:/,/^[^ n]/p' "${COMPOSE}")"
  grep -A6 -xF '  internal: &no-way-out' <<<"${networks}" | grep -qxF '    internal: true' || fail "not internal: ${networks}"
  grep -qxF '      com.docker.network.bridge.gateway_mode_ipv4: isolated' <<<"${networks}" || fail "host still reachable: ${networks}"
  for name in hermes metrics; do
    grep -qxF "  ${name}: *no-way-out" <<<"${networks}" || fail "${name} has a way out"
  done
}

# Prometheus has no login, and Grafana a well-known default one.
test_monitoring_is_local_and_away_from_the_gateway() {
  local entry
  entry="$(compose_block prometheus)"
  grep -qxF '    networks: [metrics, monitoring]' <<<"${entry}" || fail "unexpected networks: ${entry}"
  [[ "$(compose_ports prometheus)" == 127.0.0.1:9090:9090 ]] || fail "unexpected ports: ${entry}"
  entry="$(compose_block grafana)"
  grep -qxF '    networks: [monitoring]' <<<"${entry}" || fail "unexpected networks: ${entry}"
  [[ "$(compose_ports grafana)" == 127.0.0.1:3000:3000 ]] || fail "unexpected ports: ${entry}"
  ! grep -q 'network_mode' "${COMPOSE}" || fail "host networking in use"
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
  local relay
  relay="$(compose_block relay)"
  [[ "$(compose_block hermes-relay)" =~ image:\ haproxy:[0-9.]+-alpine@sha256:[0-9a-f]{64} ]] || fail "image is not pinned"
  [[ "${relay}" == *"<<: *relay"* ]] || fail "relay doesn't use the pinned image"
  [[ "${relay}" != *profiles:* ]] || fail "relay doesn't start with every Service"
  local port
  port="$(vllm_addr)"
  port="${port##*:}"
  [[ "$(compose_ports relay)" == "127.0.0.1:${port}:${port}" ]] || fail "unexpected ports: $(compose_ports relay)"
}

# Else a relay that starts before its target exits, or keeps a stale address.
test_relays_follow_their_target() {
  local cfg
  for cfg in vllm hermes; do
    grep -q '^  server .* resolvers docker .*init-addr none$' "${REPO_DIR}/relay/${cfg}.cfg" || fail "${cfg}.cfg"
  done
}

# HAProxy runs as another user, and a strict umask hides the checkout from it.
test_start_makes_relay_config_readable() {
  fake_complete_download
  chmod -R go-rwx "${SANDBOX}/relay"
  run_script start
  assert_status 0
  [[ "$(stat -c %a "${SANDBOX}/relay")" == *5 && "$(stat -c %a "${SANDBOX}/relay/vllm.cfg")" == *4 ]] || fail "not readable"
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
