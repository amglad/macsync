#!/bin/zsh -f
# MacSync guard: lets the other Mac's MacSync key run rsync on specific folders, and nothing else.
#
# Installed on each Mac as ~/.macsync/rsync-only.sh by `scripts/setup-ssh.sh server`.
# The other Mac's key is added to ~/.ssh/authorized_keys like this:
#
#   restrict,command="/bin/zsh -f '/Users/you/.macsync/rsync-only.sh'" ssh-ed25519 AAAA... macsync@MacBook
#
# - `restrict` turns off terminals and port/agent/X11 forwarding for that key.
# - `command=` makes sshd run THIS script no matter what the other Mac asks for. The requested
#   command line is only handed to us as text, in $SSH_ORIGINAL_COMMAND.
#
# This script allows exactly two things:
#   1. `rsync --server [--sender] <allowed options> . <folder>`  (what MacSync's rsync sends)
#   2. `macsync-check <folder>`  (answers "is this folder allowed?" for the app's Test button)
# where <folder> must resolve, after following symlinks, to one of the folders listed in
# ~/.macsync/allowed-folders, or to something inside one. That list is empty to begin with, so
# nothing is allowed until you add folders (MacSync's "Allow the other Mac to sync this folder"
# checkbox, or `setup-ssh.sh allow <folder>`).
#
# Everything else is refused: shells, `ls`, `id`, any other program, `..`, symlinks that lead
# outside, shell metacharacters, and rsync options that could follow links outside. The command
# is never handed to a shell; rsync is started directly with the checked arguments.

emulate -L zsh
setopt no_glob no_nomatch extended_glob
umask 077

readonly CONFIG_DIR="$HOME/.macsync"
readonly ALLOW_FILE="$CONFIG_DIR/allowed-folders"
readonly LOG_FILE="$CONFIG_DIR/guard.log"
readonly REQUESTS_FILE="$CONFIG_DIR/requests.tsv"
readonly MAX_REQUESTS=20

# Which Mac's key this is, from `--from <label>` in the authorized_keys forced command
# (e.g. macsync@iron). Only used to label permission requests; it grants nothing.
FROM=""
if [[ ${1-} == --from && -n ${2-} ]]; then
  FROM=${2//[^A-Za-z0-9@._-]/}
  FROM=${FROM[1,64]}
fi
readonly RSYNC=/usr/bin/rsync
readonly REAL_HOME=${HOME:A}

log_line() {
  local ip=${${SSH_CLIENT-}%% *}
  print -r -- "$(/bin/date '+%Y-%m-%d %H:%M:%S') ${ip:-local} $1" >> "$LOG_FILE" 2>/dev/null
}

deny() {
  log_line "REFUSED ($1): ${${SSH_ORIGINAL_COMMAND-}[1,300]}"
  print -u2 -r -- "macsync-guard: refused: $1"
  exit 1
}

# True if $1 is too broad to ever be an allowed folder: /, top-level system folders,
# /Users, /Volumes and any drive or user folder directly inside them, the home folder itself
# or anything above it, and the SSH / MacSync / Library folders.
too_broad() {
  local p=$1
  [[ $p == / ]] && return 0
  [[ $p == /[^/]## ]] && return 0                      # /Users, /Volumes, /Applications, /private ...
  [[ $p == /(Users|Volumes|private)/[^/]## ]] && return 0
  [[ $p == /private/[^/]##/[^/]## ]] && return 0       # /private/var/..., /private/tmp/...
  [[ $REAL_HOME == ${(b)p} || $REAL_HOME == ${(b)p}/* ]] && return 0
  local d
  for d in .ssh .macsync Library; do
    [[ $p == ${(b)REAL_HOME}/$d || $p == ${(b)REAL_HOME}/$d/* ]] && return 0
  done
  return 1
}

# Resolve a requested folder to an absolute path with all symlinks followed, without
# requiring the folder to exist yet (rsync may create the last part). Prints the result.
resolve_path() {
  local arg=$1 p part rest=""
  [[ -n $arg ]] || deny "empty path"
  for part in ${(s:/:)arg}; do
    [[ $part == .. ]] && deny "'..' is not allowed in paths"
  done
  case $arg in
    "~"|"~/") p=$HOME ;;
    "~/"*) p="$HOME/${arg#\~/}" ;;
    /*) p=$arg ;;
    *) p="$HOME/$arg" ;;   # ssh sessions start in the home folder
  esac
  p=${p//\/.\//\/}
  while [[ $p == */. ]]; do p=${p%/.}; done
  while [[ $p == */ && $p != / ]]; do p=${p%/}; done
  # Walk up to the deepest part that exists, resolve symlinks there, re-append the rest
  # (parts that don't exist yet can't be symlinks).
  while [[ ! -e $p ]]; do
    [[ -L $p ]] && deny "path goes through a broken symlink"
    [[ $p == / ]] && break
    rest="/${p:t}$rest"
    p=${p:h}
  done
  print -r -- "${p:A}$rest"
}

# Succeeds if the resolved path $1 is an allowed folder or inside one.
is_allowed() {
  local target=$1 line r
  [[ -r $ALLOW_FILE ]] || return 1
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line##[[:space:]]#}; line=${line%%[[:space:]]#}
    [[ $line == /* ]] || continue                     # skips blanks, comments, relative paths
    [[ -d $line ]] || continue
    r=${line:A}
    too_broad $r && continue
    [[ $target == ${(b)r} || $target == ${(b)r}/* ]] && return 0
  done < "$ALLOW_FILE"
  return 1
}

# External drives are mounted at /Volumes/<name>. If the drive isn't plugged in, refuse rather
# than letting rsync create /Volumes/<name>/... as a plain folder on the internal disk.
check_volume() {
  local p=$1 name mp
  [[ $p == /Volumes/?* ]] || return 0
  name=${${p#/Volumes/}%%/*}
  mp="/Volumes/$name"
  [[ -L $mp && ${mp:A} == / ]] && return 0          # the startup disk's alias
  if [[ ! -d $mp ]] || [[ $(/usr/bin/stat -f %d "$mp") == $(/usr/bin/stat -f %d /Volumes) ]]; then
    deny "the “$name” drive isn't connected"
  fi
}

# Ask this Mac's macsync app for permission: record the refused folder so the app can show
# "Allow this folder?". Only called for folders that are refused SOLELY because they aren't on
# the allow list (never for escapes, sensitive or too-broad paths, or missing drives).
# One line per folder: <epoch>\t<from>\t<mode>\t<absolute path>. Newest wins, at most
# MAX_REQUESTS lines, written to a temp file and renamed so the app never sees half a file.
# Recording a request grants nothing; only a person clicking Allow on this Mac does.
record_request() {
  local path=$1 mode=$2
  (( ${#path} <= 1024 )) || return 0
  [[ $path == *[[:cntrl:]]* ]] && return 0
  [[ -d $CONFIG_DIR ]] || return 0
  local -a lines kept
  [[ -f $REQUESTS_FILE ]] && lines=("${(@f)$(<$REQUESTS_FILE)}")
  local l
  for l in $lines; do
    [[ -z $l ]] && continue
    [[ ${l##*$'\t'} == $path ]] && continue        # dedupe: drop older request for same folder
    kept+=("$l")
  done
  kept+=("$(/bin/date +%s)"$'\t'"${FROM:-unknown}"$'\t'"$mode"$'\t'"$path")
  (( ${#kept} > MAX_REQUESTS )) && kept=("${(@)kept[-$MAX_REQUESTS,-1]}")
  local tmp="$REQUESTS_FILE.tmp.$$"
  print -r -l -- "${kept[@]}" > "$tmp" 2>/dev/null && /bin/mv -f "$tmp" "$REQUESTS_FILE" 2>/dev/null
  /bin/rm -f "$tmp" 2>/dev/null
  return 0
}

check_folder() {
  local resolved
  resolved=$(resolve_path "$1") || exit 1
  check_volume $resolved
  too_broad $resolved && deny "that folder is too broad to sync: $resolved"
  if ! is_allowed $resolved; then
    record_request "$resolved" "${2:-check}"
    deny "not an allowed folder on this Mac: $resolved (asked macsync on this Mac for permission)"
  fi
  REPLY=$resolved
}

cmd=${SSH_ORIGINAL_COMMAND-}
[[ -n $cmd ]] || deny "interactive login is not allowed"
(( ${#cmd} <= 4096 )) || deny "command too long"

# No shell metacharacters or control characters anywhere. The only backslash allowed is the
# one in '\'' (how an apostrophe inside a single-quoted path is written).
[[ $cmd == *[\`\$\;\|\&\<\>\!]* ]] && deny "shell metacharacters"
[[ $cmd == *[[:cntrl:]]* ]] && deny "control characters"
[[ ${cmd//\'\\\'\'/} == *\\* ]] && deny "backslash"

# Split into words the way a shell would, WITHOUT running anything, then remove quoting.
words=(${(z)cmd})
args=()
for w in $words; do args+=("${(Q)w}"); done

# --- macsync-check <folder> ----------------------------------------------------------------
if [[ ${args[1]} == macsync-check ]]; then
  (( ${#args} == 2 )) || deny "usage: macsync-check <folder>"
  check_folder "${args[2]}" check
  log_line "CHECK ok $REPLY"
  print -r -- "macsync-guard: allowed: $REPLY"
  exit 0
fi

# --- rsync --server [--sender] [options...] . <folder> -------------------------------------
(( ${#args} >= 4 )) || deny "only rsync is allowed"
[[ ${args[1]} == rsync || ${args[1]} == /usr/bin/rsync ]] || deny "only rsync is allowed"
[[ ${args[2]} == --server ]] || deny "only rsync server mode is allowed"

opts=(--server)
i=3
mode=receive
if [[ ${args[i]} == --sender ]]; then
  mode=send; opts+=(--sender); (( i++ ))
fi

while (( i <= ${#args} )) && [[ ${args[i]} == -* ]]; do
  a=${args[i]}
  case $a in
    # What macOS openrsync sends for `rsync -a [--delete] [--dry-run] --itemize-changes`.
    # (-c / --checksum: compare by content; used by macsync's Git mode.)
    -g|-l|-n|-o|-p|-D|-r|-t|-v|-d|-c|--checksum|--dirs|--log-format=%i|--delete|--delete-before|--delete-during|--delete-after)
      ;;
    # rsync 2.6.9 / 3.x pack flags into one word, e.g. -logDtpre.iLsfxC
    # (letters after "e." are protocol capabilities, not options).
    -[glnoprtDvdic]##(e.[A-Za-z]#)#)
      ;;
    *)
      deny "rsync option not allowed: ${a[1,40]}"
      ;;
  esac
  opts+=("$a")
  (( i++ ))
done

(( i <= ${#args} )) && [[ ${args[i]} == . ]] || deny "unexpected rsync arguments"
(( i++ ))
(( i == ${#args} )) || deny "exactly one folder must be given"
path_arg=${args[i]}
trailing=""
[[ $path_arg == */ ]] && trailing="/"

check_folder "$path_arg" $mode
log_line "ALLOWED $mode $REPLY"
exec $RSYNC "${opts[@]}" . "$REPLY$trailing"
