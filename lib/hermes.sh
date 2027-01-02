# shellcheck shell=bash
# Hermes module: the optional Hermes gateway that runs alongside a Service.
# Sourced by vllm-serve.sh.
require_defined SCRIPT_DIR MODELS_FILE VLLM_INTERNAL_ADDR HERMES_PORT || return 1
require_defined load_env set_env_var compose require_jq registry_lookup_service running_service hermes_state || return 1

HERMES_ENV_FILE="${SCRIPT_DIR}/.env.hermes"
# Mounted as a directory: a mounted file would keep showing the old content
# after the rename in hermes_write_config.
HERMES_CONFIG_FILE="${SCRIPT_DIR}/hermes/managed/config.yaml"
# The domains the gateway may reach.
HERMES_ALLOWLIST="${SCRIPT_DIR}/hermes-proxy/allowlist"
# The gateway, its way in and its way out. They only run together.
HERMES_CONTAINERS=(hermes-gateway hermes-relay hermes-proxy)

# hermes_sign_in_has USERNAME|PASSWORD: the value is set, and not just to quotes.
hermes_sign_in_has() {
  grep -Eqs "^HERMES_DASHBOARD_BASIC_AUTH_$1=['\"]?[^'\"]" "${HERMES_ENV_FILE}"
}

# hermes_sign_in_set USERNAME|PASSWORD VALUE
hermes_sign_in_set() {
  # shellcheck disable=SC1003 # $a\ ends the last line, should it lack its newline.
  sed -i -e "/^HERMES_DASHBOARD_BASIC_AUTH_$1=/d" -e '$a\' "${HERMES_ENV_FILE}"
  echo "HERMES_DASHBOARD_BASIC_AUTH_$1=$2" >>"${HERMES_ENV_FILE}"
}

# Complete the sign-in file; show a new password once.
hermes_ensure_sign_in() {
  local password user
  # Restrict the file before a password goes in.
  touch "${HERMES_ENV_FILE}"
  chmod 600 "${HERMES_ENV_FILE}"
  hermes_sign_in_has USERNAME || hermes_sign_in_set USERNAME admin
  hermes_sign_in_has PASSWORD && return
  password="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  hermes_sign_in_set PASSWORD "${password}"
  user="$(sed -n 's/^HERMES_DASHBOARD_BASIC_AUTH_USERNAME=//p' "${HERMES_ENV_FILE}")"
  echo "Sign in to the Hermes gateway as user ${user} with password ${password}"
  echo "(shown only once; stored in ${HERMES_ENV_FILE})"
}

# hermes_write_config MODEL_ID: generate the managed config, whose keys win
# over Hermes' own config.yaml (ADR 0006). JSON is valid YAML.
# The URL is vLLM's name on the internal network; localhost would be the gateway.
# Hermes' default effort is medium, which not every Service accepts. So declare
# the levels the thinkingLevelMap allows, and ask for high for this Model ID only.
hermes_write_config() {
  require_jq
  local tmp="${HERMES_CONFIG_FILE}.tmp"
  mkdir -p "$(dirname "${HERMES_CONFIG_FILE}")" || return 1
  jq --arg id "$1" --arg url "http://${VLLM_INTERNAL_ADDR}/v1" --argjson port "${HERMES_PORT}" '
    .[] | select(.id == $id)
    | .thinkingLevelMap as $map
    | (if $map == null then {} else {reasoning_efforts: (
          ["minimal", "low", "medium", "high"]
          | map(select(. as $level | ($map | has($level) | not) or $map[$level] != null))
          | . + (if $map.xhigh then ["xhigh"] else [] end))} end) as $efforts
    | {
        model: {default: $id, provider: "custom:vllm", base_url: $url, context_length: .context},
        providers: {vllm: {name: "vllm", base_url: $url, api_key: "vllm", models: {($id): (
          {context_length: .context, supports_vision: true} + $efforts)}}},
        agent: {reasoning_overrides: {($id): "high"}},
        webapp: {enabled: true, host: "0.0.0.0", port: $port}
      }' "${MODELS_FILE}" >"${tmp}" || return 1
  mv "${tmp}" "${HERMES_CONFIG_FILE}"
}

# Create the Allowlist if it is missing, and refuse an entry Squid would never
# match, such as a URL. Addresses are not supported.
hermes_check_allowlist() {
  local bad
  [[ -f "${HERMES_ALLOWLIST}" ]] || cp "${HERMES_ALLOWLIST}.example" "${HERMES_ALLOWLIST}" || return 1
  # The proxy runs as another user.
  chmod a+r "${HERMES_ALLOWLIST}" || return 1
  bad="$(grep -vE '^[[:space:]]*(#.*)?$|^\.?([A-Za-z0-9-]+\.)+[A-Za-z][A-Za-z0-9-]*$' "${HERMES_ALLOWLIST}")" || return 0
  echo "Error: not a domain in ${HERMES_ALLOWLIST}: ${bad//$'\n'/, }" >&2
  echo "Write one domain per line, such as example.com or .example.com, without https:// or a path." >&2
  return 1
}

# hermes_up MODEL_ID: start the gateway with MODEL_ID as its default model, or
# recreate it when that changed. Returns on the first failure by itself, as
# callers may run it where bash ignores errexit.
hermes_up() {
  local revision proxy_revision
  hermes_check_allowlist || return 1
  hermes_write_config "$1" || return 1
  # Created here, or Docker would create it owned by root. Hermes keeps API keys
  # in it.
  [[ -d "${HOME}/.hermes-vllm" ]] || mkdir -m 700 "${HOME}/.hermes-vllm" || return 1
  # Compose doesn't notice a changed file, but it does notice these variables.
  revision="$(sha256sum <"${HERMES_CONFIG_FILE}")" || return 1
  proxy_revision="$(sha256sum <"${HERMES_ALLOWLIST}")" || return 1
  compose --profile hermes-gateway pull "${HERMES_CONTAINERS[@]}" || return 1
  HERMES_CONFIG_REVISION="${revision%% *}" HERMES_PROXY_REVISION="${proxy_revision%% *}" \
    HERMES_UID="$(id -u)" HERMES_GID="$(id -g)" \
    compose --profile hermes-gateway up --detach --no-deps "${HERMES_CONTAINERS[@]}"
}

# Refuse a start that would bring up the gateway without a sign-in.
hermes_check() {
  [[ -n "${HERMES_GATEWAY:-}" ]] || return 0
  hermes_sign_in_has USERNAME && hermes_sign_in_has PASSWORD && return
  echo "Error: the Hermes gateway is on but lacks a user name or password in ${HERMES_ENV_FILE}." >&2
  echo "Run $(basename "$0") hermes on to create one, or hermes off." >&2
  return 1
}

# hermes_follow MODEL_ID: bring the gateway along with a started Service. It is
# optional, so its failure is only a warning.
hermes_follow() {
  [[ -n "${HERMES_GATEWAY:-}" ]] || return 0
  hermes_up "$1" && return
  echo "Warning: the Hermes gateway did not start; vLLM is not affected." >&2
  echo "Try again with $(basename "$0") hermes on." >&2
}

hermes_on() {
  local service owner model_id=""
  service="$(running_service)"
  if [[ -n "${service}" ]]; then
    owner="$(registry_lookup_service "${service}")"
    model_id="${owner%%$'\t'*}"
    if [[ -z "${model_id}" ]]; then
      echo "Error: the running ${service} is not in ${MODELS_FILE}." >&2
      return 1
    fi
  fi
  hermes_ensure_sign_in
  set_env_var HERMES_GATEWAY 1
  HERMES_GATEWAY=1
  # A gateway left running by stop keeps its model, but gets a changed sign-in.
  if [[ -z "${model_id}" && -f "${HERMES_CONFIG_FILE}" && "$(hermes_state)" != stopped ]]; then
    model_id="$(jq -r .model.default "${HERMES_CONFIG_FILE}")"
  fi
  if [[ -z "${model_id}" ]]; then
    echo "The Hermes gateway is on. It starts with the next start, as no model is running."
    return
  fi
  hermes_up "${model_id}"
}

hermes_off() {
  # First, so that a container that could not be removed is still shown as on.
  compose --profile hermes-gateway rm --stop --force "${HERMES_CONTAINERS[@]}"
  set_env_var HERMES_GATEWAY ""
  echo "The Hermes gateway is off. Its sessions and password are kept."
}

cmd_hermes() {
  load_env
  case "${1:-}" in
    on)   hermes_on ;;
    off)  hermes_off ;;
    # With the proxy, whose log names the domains it refused.
    logs) compose logs hermes-gateway hermes-proxy --follow ;;
    *)    echo "Usage: $(basename "$0") hermes on|off|logs" >&2; return 1 ;;
  esac
}
