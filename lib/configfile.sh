# shellcheck shell=bash
# shellcheck disable=SC2034  # CONFIGFILE_ADDED_NEWLINE is read by the terminal modules
# What the Ghostty, kitty and Warp modules share: finding their apps, describing the glass, and
# safe edits to the terminal's own config file.
#
# iglass adds exactly two lines to the end of the user's config: a marker comment and an
# include line, after a blank line. Removing them restores the file byte for byte, including a
# missing final newline. Symlinked dotfiles stay symlinks, permissions are kept, every write is
# atomic, and a read-only config (Nix, home-manager) is left alone.

# macos_app_path OVERRIDE NAME BUNDLE_ID — print the path of a Mac app (macOS only). A non-empty
# OVERRIDE is the only place looked at.
macos_app_path() {
  is_macos || return 0
  local candidate
  if [[ -n "$1" ]]; then
    [[ -d "$1" ]] && printf '%s\n' "$1"
    return 0
  fi
  for candidate in "/Applications/$2.app" "$HOME/Applications/$2.app"; do
    if [[ -d "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  candidate=$(mdfind "kMDItemCFBundleIdentifier == '$3'" 2>/dev/null | head -n 1)
  [[ -n "$candidate" && -d "$candidate" ]] && printf '%s\n' "$candidate"
  return 0
}

# glass_values OPTIONS_JSON — print "OPACITY BLUR" (0–1, and a radius where 0 is off) for the
# chosen variant or custom settings.
glass_values() {
  jq -nr --slurpfile palette "$IGLASS_PALETTE" --argjson o "$1" '
    $palette[0] as $p
    | (if $o.custom then $p.variants[$o.custom.base] + $o.custom.overrides else $p.variants[$o.variant] end) as $v
    | "\(((1 - $v.transparency) * 100 | round) / 100) \(if $v.blur then $v.blurRadius else 0 end)"'
}

# glass_label OPTIONS_JSON TERMINAL — "blur", or what the user actually gets.
glass_label() {
  local opacity blur
  read -r opacity blur <<<"$(glass_values "$1")"
  if [[ "$opacity" == 1 ]]; then
    printf 'opaque\n'
  elif is_linux && ! desktop_blurs "$2"; then
    printf 'transparency, no blur on this desktop\n'
  elif [[ "$blur" == 0 ]]; then
    printf 'transparency\n'
  else
    printf 'blur\n'
  fi
}

# configfile_rewrite FILE CONTENT_FILE — replace FILE's contents without breaking a symlinked
# dotfile: edit the file at the end of the links, keep its permissions, replace it atomically.
# Returns 1, changing nothing, when that file or its folder is read-only.
configfile_rewrite() {
  local real=$1 content=$2 link dir tmp mode hops=0
  while [[ -L "$real" ]]; do
    hops=$((hops + 1))
    [[ $hops -le 40 ]] || return 1 # links that go in a circle
    link=$(readlink "$real")
    [[ "$link" == /* ]] || link="$(dirname "$real")/$link"
    real=$link
  done
  dir=$(dirname "$real")
  [[ -w "$dir" ]] || return 1
  [[ ! -e "$real" || -w "$real" ]] || return 1
  temp_make tmp "$dir/.iglass-config.XXXXXX" || return 1
  cat "$content" >"$tmp" || { rm -f "$tmp"; return 1; }
  if [[ -f "$real" ]]; then
    mode=$(file_mode "$real")
    chmod "${mode:-644}" "$tmp"
  else
    chmod 644 "$tmp"
  fi
  mv -f "$tmp" "$real"
}

# configfile_has_include FILE MARKER LINE — true when FILE contains iglass's two lines.
configfile_has_include() {
  [[ -f "$1" ]] && grep -qxF "$2" "$1" && grep -qxF "$3" "$1"
}

# configfile_add_include FILE MARKER LINE BACKUP_NAME — append iglass's lines, backing the file up
# the first time. Sets CONFIGFILE_ADDED_NEWLINE to true, false, or keep (lines already there).
# Returns 1 when the file can't be written.
CONFIGFILE_ADDED_NEWLINE=keep
configfile_add_include() {
  local target=$1 marker=$2 include=$3 backup_name=$4 tmp backup_dir
  CONFIGFILE_ADDED_NEWLINE=keep
  configfile_has_include "$target" "$marker" "$include" && return 0
  CONFIGFILE_ADDED_NEWLINE=false
  mkdir -p "$(dirname "$target")" 2>/dev/null
  if [[ -f "$target" ]]; then
    backup_dir="$IGLASS_STATE_DIR/backups"
    mkdir -p "$backup_dir"
    [[ -f "$backup_dir/$backup_name" ]] || cp "$target" "$backup_dir/$backup_name"
  fi
  mkdir -p "$IGLASS_STATE_DIR"
  temp_make tmp "$IGLASS_STATE_DIR/.config-edit.XXXXXX" || return 1
  if [[ -s "$target" ]]; then
    cat "$target" >"$tmp" || { rm -f "$tmp"; return 1; }
    if [[ -n "$(tail -c 1 "$target")" ]]; then # file lacked a final newline
      printf '\n' >>"$tmp"
      CONFIGFILE_ADDED_NEWLINE=true
    fi
    printf '\n' >>"$tmp"
  fi
  if ! printf '%s\n%s\n' "$marker" "$include" >>"$tmp" || ! configfile_rewrite "$target" "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  rm -f "$tmp"
}

# configfile_remove_include FILE MARKER LINE STRIP_NEWLINE CREATED — remove iglass's two lines and
# the blank line added before them. STRIP_NEWLINE=true drops the final newline iglass added to a
# file that had none, if iglass's lines were last. CREATED=true deletes a file iglass created
# that now holds nothing else. Returns 1 when the file can't be written.
configfile_remove_include() {
  local target=$1 marker=$2 include=$3 strip=$4 created=$5 tmp
  configfile_has_include "$target" "$marker" "$include" || return 0
  temp_make tmp "$IGLASS_STATE_DIR/.config-edit.XXXXXX" || return 1
  # Not "include": that's a reserved word in gawk, the awk on Fedora and Arch.
  if ! LC_ALL=C awk -v marker="$marker" -v inc="$include" -v strip="$strip" '
    { lines[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (lines[i] == marker && lines[i + 1] == inc) {
          if (n > 0 && out[n] == "") n--   # the blank separator iglass added
          last = (i + 1 == NR)
          i++
          continue
        }
        out[++n] = lines[i]
        last = 0
      }
      for (i = 1; i <= n; i++) printf "%s%s", out[i], (i < n || !(strip == "true" && last) ? "\n" : "")
    }' "$target" >"$tmp"; then
    rm -f "$tmp" # never replace the user's config with a half-written one
    return 1
  fi
  if [[ "$created" == true ]] && ! grep -q '[^[:space:]]' "$tmp"; then
    rm -f "$target" "$tmp"
  elif ! configfile_rewrite "$target" "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  rm -f "$tmp"
}
