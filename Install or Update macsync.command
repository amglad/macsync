#!/bin/bash
# Double-click in Finder to install macsync, or update it to the latest version.
# It pulls the newest code from GitHub (main), builds the app, and installs it
# into /Applications, replacing and relaunching any running copy.
# Your sync pairs, settings and SSH keys are not touched.

cd "$(dirname "$0")" || exit 1

finish() {
    echo
    read -r -p "Press Return to close this window. " _
    exit "$1"
}

echo "macsync: install / update"
echo "========================="
echo

if ! xcode-select -p >/dev/null 2>&1 && [[ ! -d /Applications/Xcode.app ]]; then
    echo "Xcode is needed to build macsync. Install it from the App Store, open it once, then run this again."
    finish 1
fi

branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
if [[ "$branch" != "main" ]]; then
    echo "Note: this folder is on branch '$branch', not main. Skipping the update and building what's here."
elif [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "Note: there are local edits in this folder. Skipping the update so nothing is overwritten."
else
    echo "==> Getting the latest version from GitHub"
    if ! git pull --ff-only origin main; then
        echo "Couldn't update from GitHub (offline?). Building the version already here."
    fi
fi
echo

if scripts/build-app.sh --install; then
    # Keep this Mac's rsync-only guard in step with the app (only if it's been set up).
    /bin/zsh -f scripts/setup-ssh.sh update-guard || true
    echo
    echo "Done. macsync is installed and running; look for its icon in the menu bar."
    finish 0
else
    echo
    echo "The build failed. Copy the messages above and send them to Claude."
    finish 1
fi
