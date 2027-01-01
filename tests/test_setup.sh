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
