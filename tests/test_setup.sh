#!/usr/bin/env bash
# setup-cli.sh: the tool menu, its state-dependent actions and the commands.
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# run_setup INPUT ARGS...: run the sandbox setup-cli.sh; sets OUT and STATUS.
run_setup() {
  local input="$1"
  shift
  # HF_HOME would point the uninstall at the real hf CLI directory.
  unset HF_HOME
  set +e
  OUT="$(cd "${SANDBOX}" && printf '%s' "${input}" | timeout 10 ./setup-cli.sh "$@" 2>&1)"
  STATUS=$?
  set -e
}

fake_hf() {
  mkdir -p "${HOME}/.local/bin" "${HOME}/.hf-cli"
  printf '#!/bin/sh\necho version=9.8.7\n' >"${HOME}/.local/bin/hf"
  chmod +x "${HOME}/.local/bin/hf"
}

test_help_lists_every_command() {
  run_setup "" --help
  assert_status 0
  local cmd
  for cmd in hf-install hf-reinstall hf-with-transformers hf-check hf-uninstall \
    pi-install pi-check pi-update pi-uninstall jq-install jq-check; do
    assert_out_contains "  ${cmd} "
  done
}

test_unknown_command_fails() {
  run_setup "" bogus
  assert_status 1
  assert_out_contains "Unknown command: bogus"
}

test_check_reports_by_exit_status() {
  run_setup "" hf-check
  assert_status 1
  fake_hf
  run_setup "" hf-check
  assert_status 0
  assert_out_contains "9.8.7"
}

test_menu_shows_versions() {
  run_setup $'q\n'
  assert_status 0
  assert_out_contains "1) hf    not installed"
  fake_hf
  run_setup $'q\n'
  assert_out_contains "1) hf    9.8.7"
}

test_menu_eof_exits_zero() {
  run_setup ""
  assert_status 0
  run_setup $'1\n'
  assert_status 0
}

test_tool_menu_offers_what_applies() {
  run_setup $'1\nb\nq\n'
  assert_out_contains "i) install"
  assert_out_lacks "u) uninstall"
  fake_hf
  run_setup $'1\nb\nq\n'
  assert_out_contains "u) uninstall"
  assert_out_lacks "i) install"
}

test_inapplicable_key_explains_why() {
  run_setup $'1\nu\nb\nq\n'
  assert_out_contains "Not possible: hf is not installed."
  fake_hf
  run_setup $'1\ni\nb\nq\n'
  assert_out_contains "Not possible: hf is already installed."
}

test_installed_tool_without_version_output_is_installed() {
  fake_hf
  printf '#!/bin/sh\n' >"${HOME}/.local/bin/hf"
  run_setup $'q\n'
  assert_out_contains "1) hf    unknown version"
}

# hf prints this form in a plain shell.
test_version_from_coloured_multiline_output() {
  fake_hf
  printf '#!/bin/sh\nprintf "\\033[32mok hf version\\033[0m\\n  version: 9.8.7\\n"\n' >"${HOME}/.local/bin/hf"
  run_setup $'q\n'
  assert_out_contains "1) hf    9.8.7  "
}

# Install a fake pi the way its installer does, ahead of the stub on PATH.
fake_managed_pi() {
  local agent="${HOME}/.pi/agent"
  mkdir -p "${agent}/bin" "${agent}/install/releases" "${agent}/sessions" "${HOME}/.local/bin"
  echo '{"kind": "pi-managed-install"}' >"${agent}/install/managed-install.json"
  printf '#!/bin/sh\necho 1.2.3\n' >"${agent}/bin/pi"
  chmod +x "${agent}/bin/pi"
  ln -s "${agent}/bin/pi" "${HOME}/.local/bin/pi"
  # Without the stub pi, which would still be found after the uninstall, and
  # with an npm stub, so that no test can reach the real one.
  mkdir -p "${SANDBOX}/stubs"
  cp "${STUBS_DIR}"/* "${SANDBOX}/stubs/"
  rm "${SANDBOX}/stubs/pi"
  # shellcheck disable=SC2016 # expands when the stub runs
  printf '#!/bin/sh\necho "npm $*" >>"${STUB_LOG}"\n' >"${SANDBOX}/stubs/npm"
  chmod +x "${SANDBOX}/stubs/npm"
  export PATH="${HOME}/.local/bin:${SANDBOX}/stubs:/usr/bin:/bin"
}

test_pi_uninstall_removes_managed_install_and_keeps_settings() {
  fake_managed_pi
  run_setup $'2\nu\ny\nq\n'
  assert_status 0
  assert_out_contains "2) pi    not installed"
  [[ ! -L "${HOME}/.local/bin/pi" && ! -e "${HOME}/.pi/agent/install" ]] || fail "pi not removed"
  [[ -d "${HOME}/.pi/agent/sessions" ]] || fail "pi sessions removed"
  assert_log_lacks "npm uninstall"
}

# An npm uninstall that removes nothing is an error, not a success.
test_pi_uninstall_fails_when_pi_remains() {
  fake_managed_pi
  rm -r "${HOME}/.pi/agent/install"
  run_setup "" pi-uninstall
  assert_status 1
  assert_log_contains "npm uninstall -g @earendil-works/pi-coding-agent"
  assert_out_contains "pi is still installed"
}

# The stub curl prints the "install script" that setup-cli.sh pipes to bash.
test_menu_install_runs_and_returns_to_menu() {
  echo 'echo installer ran' >"${STUB_CURL_OUT}"
  run_setup $'1\ni\nq\n'
  assert_status 0
  assert_out_contains "installer ran"
}

test_menu_survives_failed_install() {
  export STUB_CURL_FAIL=1
  run_setup $'1\ni\n?\nq\n'
  assert_status 0
  assert_out_contains "Unknown choice: ?"
}

test_menu_uninstall_asks_first() {
  fake_hf
  run_setup $'1\nu\n\nq\n'
  assert_out_contains "Nothing removed."
  [[ -x "${HOME}/.local/bin/hf" ]] || fail "hf removed without a yes"
  run_setup $'1\nu\ny\nq\n'
  assert_status 0
  [[ ! -e "${HOME}/.local/bin/hf" && ! -e "${HOME}/.hf-cli" ]] || fail "hf not removed"
}

run_tests
