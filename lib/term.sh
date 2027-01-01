# shellcheck shell=bash
# Terminal module: colours, prompts and menu rows shared by vllm-serve.sh and
# setup-cli.sh. Depends on no other module.

# Colour only on a terminal, and never with NO_COLOR set (https://no-color.org).
# Decided once here: inside $(term_paint ...) stdout is always a pipe.
TERM_COLOR=""
[[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != dumb ]] && TERM_COLOR=1

# term_paint STYLE TEXT: print TEXT in a style, without a newline. Pad TEXT
# before painting: colour codes would count towards a printf width.
term_paint() {
  local code
  case "$1" in
    bold)  code=1 ;;
    dim)   code=2 ;;
    good)  code=32 ;;
    warn)  code=33 ;;
    key)   code="1;36" ;;
    *)     code=0 ;;
  esac
  if [[ -n "${TERM_COLOR}" ]]; then
    printf '\e[%sm%s\e[0m' "${code}" "$2"
  else
    printf '%s' "$2"
  fi
}

# term_menu_row LABEL KEY TEXT [KEY TEXT]...: print one row of menu choices.
term_menu_row() {
  local gap=" "
  printf '  %s' "$(term_paint dim "$(printf '%-7s' "$1")")"
  shift
  while (( $# )); do
    printf '%s%s %s' "${gap}" "$(term_paint key "$1)")" "$2"
    gap="   "
    shift 2
  done
  echo ""
}

# term_read_choice PROMPT: read one line into REPLY, without surrounding
# blanks. Fails at end of input.
term_read_choice() {
  REPLY=""
  # The last line may lack a newline: read then fails but still fills REPLY.
  read -r -p "$1" REPLY || [[ -n "${REPLY}" ]] || { echo ""; return 1; }
}

# term_confirm QUESTION: succeed only on an explicit y or yes.
term_confirm() {
  term_read_choice "$1 [y/N] " || return 1
  [[ "${REPLY,,}" == y || "${REPLY,,}" == yes ]]
}

# term_run COMMAND...: run a menu action so that nothing it does ends the menu:
# not a failure, not an exit, and not Ctrl+C (which ends only the action).
# Call it as a plain command: in a ||, && or if context bash ignores errexit,
# and the action would carry on after a failed step.
term_run() {
  trap : INT
  set +e
  ( set -e; "$@" )
  set -e
  trap - INT
}
