#!/usr/bin/env bash
set -euo pipefail

## Install / manage the Hugging Face CLI, pi agent CLI and jq (read by vllm-serve.sh)

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib/term.sh
source "${SCRIPT_DIR}/lib/term.sh"

HF_CLI_BIN="${HOME}/.local/bin/hf"
HF_CLI_DIR="${HF_HOME:+${HF_HOME}/cli}"
HF_CLI_DIR="${HF_CLI_DIR:-${HOME}/.hf-cli}"

## Hugging Face CLI
# Source: https://huggingface.co/docs/huggingface_hub/en/guides/cli

cmd_hf_install() {
  curl -LsSf https://hf.co/cli/install.sh | bash
}

cmd_hf_reinstall() {
  curl -LsSf https://hf.co/cli/install.sh | bash -s -- --force
}

cmd_hf_with_transformers() {
  curl -LsSf https://hf.co/cli/install.sh | bash -s -- --with-transformers
}

cmd_hf_check() {
  if [[ -x "${HF_CLI_BIN}" ]]; then
    echo "hf CLI found at ${HF_CLI_BIN}"
    "${HF_CLI_BIN}" version
  else
    echo "hf CLI not installed (expected at ${HF_CLI_BIN})."
    exit 1
  fi
}

cmd_hf_uninstall() {
  rm -f "${HF_CLI_BIN}"
  rm -rf "${HF_CLI_DIR}"
  echo "Removed ${HF_CLI_BIN} and ${HF_CLI_DIR}"
}

## pi agent CLI
# Source: https://pi.dev

cmd_pi_install() {
  curl -fsSL https://pi.dev/install.sh | sh
}

cmd_pi_check() {
  if command -v pi &>/dev/null; then
    echo "pi agent CLI found"
    pi --version
  else
    echo "pi agent CLI not installed."
    exit 1
  fi
}

cmd_pi_update() {
  pi update
}

cmd_pi_uninstall() {
  npm uninstall -g @earendil-works/pi-coding-agent
}

## jq (reads models.json in vllm-serve.sh)

cmd_jq_install() {
  sudo apt-get install -y jq
}

cmd_jq_check() {
  if command -v jq &>/dev/null; then
    echo "jq found"
    jq --version
  else
    echo "jq not installed."
    exit 1
  fi
}

usage() {
  cat <<USAGE
Usage: $(basename "$0") [command]

Run without a command for an interactive menu.

$(term_paint bold "Hugging Face CLI (hf): downloads the models")
  hf-install            Install hf (reuses an existing virtual environment)
  hf-reinstall          Recreate the virtual environment
  hf-with-transformers  Install hf with the transformers extra
  hf-check              Show whether hf is installed, and its version
  hf-uninstall          Remove hf and its virtual environment

$(term_paint bold "pi agent CLI (pi): coding agent for the local server")
  pi-install            Install pi
  pi-check              Show whether pi is installed, and its version
  pi-update             Update pi to the latest version
  pi-uninstall          Remove pi (keeps ~/.pi config)

$(term_paint bold "jq: reads models.json, required by vllm-serve.sh")
  jq-install            Install jq via apt (asks for your sudo password)
  jq-check              Show whether jq is installed, and its version
USAGE
}

# Print the installed version of hf, pi or jq (empty when not installed).
tool_version() {
  local version=""
  case "$1" in
    hf) [[ ! -x "${HF_CLI_BIN}" ]] || version="$("${HF_CLI_BIN}" version 2>/dev/null)" || version="unknown version" ;;
    pi) ! command -v pi &>/dev/null || version="$(pi --version 2>/dev/null)" || version="unknown version" ;;
    jq) ! command -v jq &>/dev/null || version="$(jq --version 2>/dev/null)" || version="unknown version" ;;
  esac
  # "version=2.9.0" (hf) and "jq-1.7" become plain numbers.
  version="${version%%$'\n'*}"
  version="${version#version=}"
  echo "${version#jq-}"
}

# print_tool_row NUMBER TOOL PURPOSE
print_tool_row() {
  local version style=good
  version="$(tool_version "$2")"
  [[ -n "${version}" ]] || { version="not installed"; style=warn; }
  echo "  $(term_paint key "$1)") $(printf '%-4s' "$2")  $(term_paint "${style}" "$(printf '%-15s' "${version}")")  $3"
}

# confirm_uninstall WHAT COMMAND: run COMMAND after an explicit yes.
confirm_uninstall() {
  if term_confirm "Remove $1?"; then
    "$2"
  else
    echo "Nothing removed."
  fi
}

# Show one tool and the actions that apply to it. Returns to the tool list
# after an action. Exits at end of input: a failure status would need a || in
# the caller, which would turn errexit off for every action (see term_run).
tool_menu() {
  local tool="$1" version
  version="$(tool_version "${tool}")"
  echo ""
  echo "$(term_paint bold "${tool}")  ${version:-not installed}"
  echo ""
  case "${tool}:${version:+installed}" in
    hf:)          term_menu_row "" i "install" t "install with transformers" b "back" ;;
    hf:installed) term_menu_row "" r "reinstall" t "add transformers" u "uninstall" b "back" ;;
    pi:)          term_menu_row "" i "install" b "back" ;;
    pi:installed) term_menu_row "" r "update" u "uninstall" b "back" ;;
    jq:)          term_menu_row "" i "install with apt (sudo)" b "back" ;;
    jq:installed) echo "  Nothing to do: apt keeps jq up to date."; return 0 ;;
  esac
  echo ""
  while true; do
    term_read_choice "> " || exit 0
    case "${tool}:${version:+installed}:${REPLY,,}" in
      hf::i)           term_run cmd_hf_install ;;
      hf:*:t)          term_run cmd_hf_with_transformers ;;
      hf:installed:r)  term_run cmd_hf_reinstall ;;
      hf:installed:u)  term_run confirm_uninstall "${HF_CLI_BIN} and ${HF_CLI_DIR}" cmd_hf_uninstall ;;
      pi::i)           term_run cmd_pi_install ;;
      pi:installed:r)  term_run cmd_pi_update ;;
      pi:installed:u)  term_run confirm_uninstall "the pi agent CLI (keeps ~/.pi config)" cmd_pi_uninstall ;;
      jq::i)           term_run cmd_jq_install ;;
      *:b|*:q)         return 0 ;;
      *:)              continue ;;
      *)               echo "Unknown choice: ${REPLY}"; continue ;;
    esac
    # A new install may be at a path bash has not looked up yet.
    hash -r
    return 0
  done
}

menu() {
  while true; do
    echo ""
    term_paint bold "Command-line tools for vllm-serve"
    echo ""
    echo ""
    print_tool_row 1 hf "downloads the models"
    print_tool_row 2 pi "coding agent for the local server (optional)"
    print_tool_row 3 jq "reads models.json (required)"
    echo ""
    term_read_choice "Tool (1-3), or q to quit: " || return 0
    case "${REPLY,,}" in
      "")    ;;
      1|hf)  tool_menu hf ;;
      2|pi)  tool_menu pi ;;
      3|jq)  tool_menu jq ;;
      q)     return 0 ;;
      *)     echo "Unknown choice: ${REPLY}" ;;
    esac
  done
}

case "${1:-}" in
  hf-install)           cmd_hf_install ;;
  hf-reinstall)         cmd_hf_reinstall ;;
  hf-with-transformers) cmd_hf_with_transformers ;;
  hf-check)             cmd_hf_check ;;
  hf-uninstall)         cmd_hf_uninstall ;;
  pi-install)           cmd_pi_install ;;
  pi-check)             cmd_pi_check ;;
  pi-update)            cmd_pi_update ;;
  pi-uninstall)         cmd_pi_uninstall ;;
  jq-install)           cmd_jq_install ;;
  jq-check)             cmd_jq_check ;;
  help|--help|-h)       usage ;;
  "")                   menu ;;
  *)                    echo "Unknown command: $1" >&2; usage >&2; exit 1 ;;
esac
