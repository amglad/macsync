#!/bin/zsh -f
# macsync SSH setup. Run it on BOTH Macs (each Mac is a client and a server).
#
#   scripts/setup-ssh.sh client                  Create this Mac's MacSync key and print its public key
#   scripts/setup-ssh.sh server '<public key>'   Let the OTHER Mac's key in, locked to rsync on allowed folders
#   scripts/setup-ssh.sh allow <folder>          Allow the other Mac to sync this folder on this Mac
#   scripts/setup-ssh.sh disallow <folder>       Remove a folder from the allow list
#   scripts/setup-ssh.sh list                    Show allowed folders
#   scripts/setup-ssh.sh status                  Show key, guard, authorized_keys and allow-list state
#   scripts/setup-ssh.sh test <user@host> [folder]   Check the other Mac is locked down (and folder allowed)
#   scripts/setup-ssh.sh update-guard            Refresh the installed rsync-only guard from this repo
#   scripts/setup-ssh.sh sudo-steps              Print the System Settings / sudo steps (never run here)
#
# Always uses Apple's own tools by full path (/usr/bin/ssh, ssh-add, ssh-keygen): Homebrew's
# OpenSSH, if installed, doesn't support the macOS keychain options.
#
# This script only touches: ~/.ssh/macsync_ed25519(.pub), ~/.ssh/authorized_keys (after making a
# backup), and ~/.macsync/. It never changes system files, Remote Login or sshd settings.

emulate -L zsh
setopt err_return no_unset pipe_fail extended_glob no_glob

SCRIPT_DIR=${0:A:h}
KEY="$HOME/.ssh/macsync_ed25519"
CONFIG_DIR="$HOME/.macsync"
GUARD="$CONFIG_DIR/rsync-only.sh"
ALLOW_FILE="$CONFIG_DIR/allowed-folders"
AUTH_KEYS="$HOME/.ssh/authorized_keys"
SSH=/usr/bin/ssh
SSH_ADD=/usr/bin/ssh-add
SSH_KEYGEN=/usr/bin/ssh-keygen

bold() { print -P "%B$*%b"; }
info() { print -r -- "$*"; }
die()  { print -u2 -r -- "Error: $*"; exit 1; }

ensure_config_dir() {
  mkdir -p "$CONFIG_DIR"
  chmod 700 "$CONFIG_DIR"
  if [[ ! -f $ALLOW_FILE ]]; then
    cat > "$ALLOW_FILE" <<'EOF'
# macsync: folders on this Mac that the OTHER Mac may push to / pull from over SSH.
# One absolute path per line. Anything inside a listed folder is included.
# Empty = nothing allowed. Edit with macsync › Settings › Allowed folders or `scripts/setup-ssh.sh allow|disallow <folder>`.
EOF
    chmod 600 "$ALLOW_FILE"
  fi
}

# Same rules as the guard (rsync-only.sh) and the app.
too_broad() {
  local p=$1 home=${HOME:A} d
  [[ $p == / ]] && return 0
  [[ $p == /[^/]## ]] && return 0
  [[ $p == /(Users|Volumes|private)/[^/]## ]] && return 0
  [[ $p == /private/[^/]##/[^/]## ]] && return 0
  [[ $home == ${(b)p} || $home == ${(b)p}/* ]] && return 0
  for d in .ssh .macsync Library; do
    [[ $p == ${(b)home}/$d || $p == ${(b)home}/$d/* ]] && return 0
  done
  return 1
}

key_has_passphrase() {
  ! $SSH_KEYGEN -y -P "" -f "$KEY" >/dev/null 2>&1
}

key_loaded() {
  local fp
  fp=$($SSH_KEYGEN -lf "$KEY.pub" 2>/dev/null | awk '{print $2}')
  [[ -n $fp ]] && $SSH_ADD -l 2>/dev/null | grep -qF -- "$fp"
}

cmd_client() {
  mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
  if [[ -f $KEY ]]; then
    info "macsync key already exists: $KEY"
  else
    bold "Creating macsync's own SSH key ($KEY)"
    info "You'll be asked for a passphrase. Recommended: set one. It's saved in your macOS keychain"
    info "next, so macsync can use the key without asking you each time."
    $SSH_KEYGEN -t ed25519 -a 100 -f "$KEY" -C "macsync@$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
  fi
  chmod 600 "$KEY"
  info ""
  if key_has_passphrase; then
    bold "Saving the key's passphrase in the macOS keychain (type the passphrase once more)"
    $SSH_ADD --apple-use-keychain "$KEY" \
      || die "couldn't save the passphrase to the keychain. Run: $SSH_ADD --apple-use-keychain $KEY"
    key_loaded || die "the key still isn't loaded. Run: $SSH_ADD --apple-use-keychain $KEY   then: $SSH_ADD -l"
    info "✓ Passphrase saved in the keychain and key loaded. macsync can use it without asking."
  else
    info "This key has no passphrase, so there's nothing to save in the keychain."
  fi
  info ""
  bold "This Mac's macsync public key (safe to share, it can't be used to log in by itself):"
  info ""
  cat "$KEY.pub"
  info ""
  info "Next: on the OTHER Mac, from its macsync folder, run:"
  info ""
  info "  scripts/setup-ssh.sh server '$(cat "$KEY.pub")'"
  info ""
  info "(Copy that line over with AirDrop, Notes or Messages. A public key isn't secret.)"
}

cmd_server() {
  local pub=${1-}
  [[ $pub == - ]] && pub=$(cat)
  [[ -f $pub ]] && pub=$(cat -- "$pub")
  pub=${pub//$'\r'/}
  pub=${pub##[[:space:]]#}; pub=${pub%%[[:space:]]#}
  [[ -n $pub ]] || die "usage: setup-ssh.sh server '<the other Mac's macsync_ed25519.pub line>'"
  local -a parts=(${=pub})
  (( ${#parts} >= 2 )) || die "that doesn't look like a public key line"
  [[ ${parts[1]} == ssh-ed25519 ]] || die "expected an ssh-ed25519 key (from 'setup-ssh.sh client'), got: ${parts[1]}"
  [[ ${parts[2]} == [A-Za-z0-9+/]##(=|==|) ]] || die "the key data looks damaged"
  [[ $pub != *[\"\\]* ]] || die "the key line contains quotes or backslashes"
  local -a own=(${=$(cat "$KEY.pub" 2>/dev/null)})
  [[ ${own[2]-} != ${parts[2]} ]] \
    || die "that's THIS Mac's own macsync key. Run 'client' on the other Mac and paste ITS key here."

  bold "Installing the rsync-only guard → $GUARD"
  ensure_config_dir
  [[ -f $SCRIPT_DIR/rsync-only.sh ]] || die "can't find $SCRIPT_DIR/rsync-only.sh"
  cp "$SCRIPT_DIR/rsync-only.sh" "$GUARD"
  chmod 700 "$GUARD"

  mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
  touch "$AUTH_KEYS"; chmod 600 "$AUTH_KEYS"
  local backup="$AUTH_KEYS.macsync-backup-$(date +%Y%m%d-%H%M%S)"
  cp -p "$AUTH_KEYS" "$backup"
  info "Backed up authorized_keys → $backup"

  local comment=${parts[3,-1]}
  local line
  line=$(forced_command_line "${parts[1]} ${parts[2]}${comment:+ $comment}")
  # Drop any existing line for this same key (restricted or not), then add the restricted one.
  local tmp="$AUTH_KEYS.macsync-tmp"
  grep -v -F -- "${parts[2]}" "$AUTH_KEYS" > "$tmp" || true
  print -r -- "$line" >> "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$AUTH_KEYS"
  bold "Added the other Mac's key to $AUTH_KEYS, locked to:"
  info "  $line"
  info ""
  info "That key can now ONLY run rsync on folders you allow. Nothing is allowed yet."
  info "Allow folders with macsync › Settings › Allowed folders › Add folder…, or:"
  info "  scripts/setup-ssh.sh allow ~/Projects/capture"
  info ""
  cmd_sudo_steps
}

# A label for permission requests ("macsync@iron"), from the key's comment. Letters, digits
# and @._- only, so it's safe inside the forced command.
key_label() {
  local -a w=(${=1})
  local label=${w[3]-}
  label=${label//[^A-Za-z0-9@._-]/}
  print -r -- ${${label[1,64]}:-other-mac}
}

# The authorized_keys line for a MacSync key: restricted, forced through the guard.
forced_command_line() {
  local key=$1
  print -r -- "restrict,command=\"/bin/zsh -f '$GUARD' --from $(key_label "$key")\" $key"
}

# Rewrite existing MacSync lines in authorized_keys to the current forced-command format
# (adds --from <label> for permission requests). Backs up the file first. Idempotent.
refresh_authorized_keys() {
  [[ -f $AUTH_KEYS ]] || return 0
  grep -q 'rsync-only.sh' "$AUTH_KEYS" || return 0
  local -a out
  local l changed=0 key new
  while IFS= read -r l || [[ -n $l ]]; do
    if [[ $l == restrict,command=*rsync-only.sh* ]]; then
      key=${l#*\" }                     # everything after the closing quote of command="…"
      new=$(forced_command_line "$key")
      [[ $new != $l ]] && changed=1
      out+=("$new")
    else
      out+=("$l")
    fi
  done < "$AUTH_KEYS"
  (( changed )) || return 0
  cp -p "$AUTH_KEYS" "$AUTH_KEYS.macsync-backup-$(date +%Y%m%d-%H%M%S)"
  local tmp="$AUTH_KEYS.macsync-tmp"
  print -r -l -- "${out[@]}" > "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$AUTH_KEYS"
  info "Updated the other Mac's key entry in authorized_keys (adds the label used for permission requests)."
}

expand_tilde() {
  case $1 in
    "~") print -r -- "$HOME" ;;
    "~/"*) print -r -- "$HOME/${1#\~/}" ;;
    *) print -r -- "$1" ;;
  esac
}

cmd_update_guard() {
  if [[ ! -f $GUARD ]]; then
    info "No guard installed on this Mac yet (nothing to update)."
    return 0
  fi
  if cmp -s "$GUARD" "$SCRIPT_DIR/rsync-only.sh"; then
    info "Guard is up to date."
  else
    cp "$SCRIPT_DIR/rsync-only.sh" "$GUARD"
    chmod 700 "$GUARD"
    info "Updated the rsync-only guard: $GUARD"
  fi
  refresh_authorized_keys
}

cmd_allow() {
  local f=${1-}
  [[ -n $f ]] || die "usage: setup-ssh.sh allow <folder>"
  f=$(expand_tilde "$f")
  [[ -d $f ]] || die "$f is not an existing folder"
  local r=${f:A}
  too_broad "$r" && die "$r is too broad. Allow a specific project folder instead."
  ensure_config_dir
  if grep -qxF -- "$r" "$ALLOW_FILE"; then
    info "Already allowed: $r"
  else
    print -r -- "$r" >> "$ALLOW_FILE"
    info "Allowed: $r"
  fi
}

cmd_disallow() {
  local f=${1-}
  [[ -n $f ]] || die "usage: setup-ssh.sh disallow <folder>"
  [[ -f $ALLOW_FILE ]] || { info "Nothing is allowed."; return 0; }
  local r=$f e
  e=$(expand_tilde "$f")
  [[ -e $e ]] && r=${e:A}
  local tmp="$ALLOW_FILE.tmp"
  grep -vxF -- "$r" "$ALLOW_FILE" | grep -vxF -- "$f" > "$tmp" || true
  mv "$tmp" "$ALLOW_FILE"; chmod 600 "$ALLOW_FILE"
  info "Removed: $r"
}

cmd_list() {
  if [[ -f $ALLOW_FILE ]] && grep -q '^/' "$ALLOW_FILE"; then
    bold "Folders the other Mac may sync on this Mac:"
    grep '^/' "$ALLOW_FILE" | sed 's/^/  /'
  else
    info "No folders allowed. The other Mac can't sync anything on this Mac."
  fi
}

cmd_status() {
  bold "This Mac as a CLIENT (pushing/pulling from here)"
  if [[ -f $KEY ]]; then
    info "  key: $KEY ✓"
    if ! key_has_passphrase; then info "  passphrase: none"
    elif key_loaded; then info "  passphrase: unlocked (loaded from keychain) ✓"
    else info "  passphrase: key is LOCKED. Run: $SSH_ADD --apple-use-keychain $KEY"; fi
  else
    info "  key: missing. Run: scripts/setup-ssh.sh client"
  fi
  info ""
  bold "This Mac as a SERVER (the other Mac syncing to/from here)"
  if [[ -x $GUARD ]]; then
    if cmp -s "$GUARD" "$SCRIPT_DIR/rsync-only.sh"; then info "  guard: $GUARD ✓ (up to date)"
    else info "  guard: $GUARD (older than the repo copy; run: scripts/setup-ssh.sh update-guard)"; fi
  else
    info "  guard: not installed"
  fi
  if [[ -f $AUTH_KEYS ]]; then
    local n_mac n_other
    n_mac=$(grep -c 'rsync-only.sh' "$AUTH_KEYS" || true)
    n_other=$(grep -v '^#' "$AUTH_KEYS" | grep -v '^[[:space:]]*$' | grep -vc 'rsync-only.sh' || true)
    info "  authorized_keys: $n_mac macsync key(s) locked to rsync, $n_other other key(s)"
    (( n_other > 0 )) && info "  ⚠︎ The other key(s) are NOT restricted by macsync. Make sure you recognise them."
  else
    info "  authorized_keys: none"
  fi
  cmd_list | sed 's/^/  /'
  info ""
  if /usr/bin/nc -z -G 1 127.0.0.1 22 >/dev/null 2>&1; then
    info "  Remote Login: appears to be ON"
  else
    info "  Remote Login: appears to be OFF (the other Mac can't connect here)"
  fi
  if [[ -f /etc/ssh/sshd_config.d/100-macsync.conf ]]; then
    info "  Password logins over SSH: disabled by /etc/ssh/sshd_config.d/100-macsync.conf ✓"
  else
    info "  Password logins over SSH: still enabled (see: scripts/setup-ssh.sh sudo-steps)"
  fi
}

cmd_test() {
  local dest=${1-} folder=${2-}
  [[ -n $dest ]] || die "usage: setup-ssh.sh test <user@host> [remote folder]"
  [[ -f $KEY ]] || die "no macsync key yet. Run: scripts/setup-ssh.sh client"
  local -a opts=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o PasswordAuthentication=no
                 -o KbdInteractiveAuthentication=no -o UseKeychain=yes -o AddKeysToAgent=yes
                 -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5)
  local out rc
  out=$($SSH $opts "$dest" id 2>&1) && rc=0 || rc=$?
  if (( rc == 0 )); then
    bold "⚠︎ WARNING: the key ran 'id' on $dest. It has FULL shell access:"; info "  $out"; return 1
  elif [[ $out == *macsync-guard:* ]]; then
    bold "✓ Connected to $dest. Locked down: rsync only."
  else
    bold "✗ Couldn't connect with macsync's key:"; info "  $out"
    if [[ $out == *"Permission denied"* ]]; then
      if key_has_passphrase && ! key_loaded; then
        info "  Likely cause: this Mac's macsync key is locked. Run:  $SSH_ADD --apple-use-keychain $KEY"
      else
        info "  Likely cause: $dest doesn't have this Mac's key. On $dest run: scripts/setup-ssh.sh server '$(cat "$KEY.pub")'"
      fi
    fi
    return 1
  fi
  if [[ -n $folder ]]; then
    local p=$folder sq="'\\''"
    [[ $p == "~/"* ]] && p=${p#\~/}
    [[ $p == "~" ]] && p=.
    local q="'${p//\'/$sq}'"
    out=$($SSH $opts "$dest" "macsync-check $q" 2>&1) && rc=0 || rc=$?
    if (( rc == 0 )); then bold "✓ $folder is allowed on $dest."
    else bold "✗ $folder is NOT allowed on $dest:"; info "  $out"
         info "  On $dest, run: scripts/setup-ssh.sh allow $folder   (or tick it in macsync there)"; return 1; fi
  fi
}

cmd_sudo_steps() {
  cat <<'EOF'
──────────────────────────────────────────────────────────────────────────────
Steps that need you (System Settings / an admin password). This script never does these.

1. Turn on Remote Login, for your user only
   System Settings › General › Sharing › Remote Login → ON
   Click ⓘ next to it → "Allow access for: Only these users" → make sure only your user is listed.
   ("Allow full disk access for remote users" can stay OFF.)

2. Turn off password logins over SSH (keys only)
   Paste this in Terminal (asks for your Mac password):

     printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' | sudo tee /etc/ssh/sshd_config.d/100-macsync.conf

   Then turn Remote Login off and on again in System Settings so it takes effect.
   This affects ALL SSH logins to this Mac: from now on only keys in ~/.ssh/authorized_keys work.
   It doesn't affect screen sharing, file sharing or logging in at the Mac itself.
   To undo:  sudo rm /etc/ssh/sshd_config.d/100-macsync.conf   (then toggle Remote Login again)

3. Check it from the OTHER Mac:
     scripts/setup-ssh.sh test you@this-mac.local ~/Projects/some-allowed-folder
   It should say "Locked down: rsync only".
   And this should be refused (no password prompt):
     ssh -o PubkeyAuthentication=no you@this-mac.local
──────────────────────────────────────────────────────────────────────────────
EOF
}

case ${1-help} in
  client)     cmd_client ;;
  server)     shift; cmd_server "${1-}" ;;
  allow)      shift; cmd_allow "${1-}" ;;
  disallow)   shift; cmd_disallow "${1-}" ;;
  list)       cmd_list ;;
  status)     cmd_status ;;
  test)       shift; cmd_test "${1-}" "${2-}" ;;
  update-guard) cmd_update_guard ;;
  sudo-steps) cmd_sudo_steps ;;
  *)          sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' ;;
esac
