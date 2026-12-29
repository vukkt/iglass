# shellcheck shell=bash
# iglass's own record of what it installed and which iTerm2 settings it changed (state.json).

# _state_jq JQ_ARGS… — run jq with the state as input; a missing or damaged file counts as {}.
# The last argument is the filter.
_state_jq() {
  local file=$IGLASS_STATE_FILE filter=${*: -1}
  [[ -f "$file" && -r "$file" ]] || file=/dev/null
  jq -Rs "${@:1:$#-1}" \
    "(try fromjson catch null) | (if type == \"object\" then . else {} end) | $filter" "$file"
}

state_read() {
  _state_jq .
}

# state_get FILTER [jq args...] — query the state; prints nothing for missing values.
state_get() {
  local filter=$1
  shift
  _state_jq -r "$@" "$filter // empty"
}

# state_update FILTER [jq args...] — apply a jq update to the state and save it atomically.
state_update() {
  local filter=$1 tmp
  shift
  mkdir -p "$IGLASS_STATE_DIR" || die "Could not create $IGLASS_STATE_DIR."
  temp_make tmp "$IGLASS_STATE_DIR/.state.json.XXXXXX" || die "Could not create a temporary file."
  if ! _state_jq "$@" "$filter" >"$tmp"; then
    rm -f "$tmp"
    die "Internal error: could not update $IGLASS_STATE_FILE."
  fi
  mv -f "$tmp" "$IGLASS_STATE_FILE"
}

state_clear_install() {
  [[ -f "$IGLASS_STATE_FILE" ]] || return 0
  state_update 'del(.options, .installedAt, .version)'
}

now_iso() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}
