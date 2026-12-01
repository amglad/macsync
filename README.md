# MacSync

A small personal menu bar app to keep project folders in sync between two Macs on the same network, such as a Mac mini at home and a MacBook Pro you take out with you.

You choose the direction every time:

- **Push (this Mac → other):** make the other Mac's folder match this one.
- **Pull (other → this Mac):** make this Mac's folder match the other one.

Every sync starts with a **dry run**. The preview lists what will be created, changed and **deleted**, with counts, and nothing is touched until you click **Push Now** / **Pull Now**. Under the hood it runs `/usr/bin/rsync -a --delete` over `/usr/bin/ssh`.

It's meant for carrying **uncommitted work** between machines. `.git/`, `.env` and other untracked files are synced on purpose. Build output is skipped.

> ⚠️ **The target side is overwritten.** A push makes the other Mac's folder an exact mirror of this one (and a pull does the reverse). Files that exist only on the target are **deleted**, and target files that differ are replaced, even if they're newer. Always read the preview, and untick "Delete … items" if you're not sure. This is a mirror, not a two-way merge: if you edited the same folder on both Macs since the last sync, pick one side, or commit/stash first.

## Requirements

- macOS 14 or newer on both Macs. Tested with the `openrsync` that ships with current macOS; the older samba `rsync 2.6.9` works too.
- Xcode installed, needed to build. The SwiftUI macros aren't included in Command Line Tools alone, and the build script picks up `/Applications/Xcode.app` automatically.
- The same app installed on both Macs, so you can push or pull from either one.

## Build & install

```bash
git clone https://github.com/amglad/macsync.git
cd macsync
scripts/build-app.sh            # builds ./MacSync.app
scripts/build-app.sh --install  # builds, copies to /Applications and launches it
```

The app has no Dock icon. Look for the ⟳ icon in the menu bar. To start it at login, add MacSync in **System Settings › General › Login Items**.

For development:

```bash
swift build      # if xcode-select points at Command Line Tools, prefix with
swift test       #   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift run MacSync
```

The app isn't sandboxed (it needs to run `rsync` and `ssh`) and is only ad-hoc signed, so it's for personal use, not distribution.

## SSH setup (once per Mac pair)

MacSync connects with `ssh -o BatchMode=yes`, so it never asks for a password. You need key-based login from each Mac to the other.

1. **Turn on Remote Login on both Macs:** System Settings › General › Sharing › **Remote Login** → on. Click ⓘ and allow access for your user. Note the hostname shown there, e.g. `Mitchs-Mac-mini.local`. You can also change it under Sharing › Local hostname.

2. **Create an SSH key on each Mac** (skip this if `~/.ssh/id_ed25519` already exists):
   ```bash
   ssh-keygen -t ed25519
   ```
   Press Return to accept the defaults. A passphrase is fine if you use the macOS keychain; see the tip below.

3. **Copy each Mac's public key to the other Mac.** On the MacBook:
   ```bash
   ssh-copy-id mitchglad@Mitchs-Mac-mini.local
   ```
   and on the Mac mini, the same command pointed at the MacBook's hostname. If `ssh-copy-id` isn't available, append the key by hand:
   ```bash
   cat ~/.ssh/id_ed25519.pub | ssh mitchglad@OTHER-MAC.local 'mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'
   ```

4. **Test it.** This must print `ok` without asking for a password:
   ```bash
   ssh -o BatchMode=yes mitchglad@OTHER-MAC.local echo ok
   ```
   The first time you connect, run it once without `-o BatchMode=yes` so you can accept the host key.

**Tip: key with a passphrase.** Add this to `~/.ssh/config` so the passphrase is stored in the keychain and the app can use the key:

```
Host *.local
    UseKeychain yes
    AddKeysToAgent yes
    IdentityFile ~/.ssh/id_ed25519
```

Then run `ssh-add --apple-use-keychain ~/.ssh/id_ed25519` once.

## Using it

1. Click the menu bar icon, then **Settings…**
2. Under **Other Mac**, set the host (e.g. `Mitchs-Mac-mini.local` on the MacBook, and the MacBook's hostname on the mini) and the user (defaults to your username). Click **Test connection**.
3. Click **Add folder pair…**, choose a folder on this Mac, and type its path on the other Mac. `~` works, e.g. `~/Projects/MyPlugin`. Keeping the same path on both Macs is simplest. Optionally add extra exclude patterns, one per line.
4. In the menu bar popover, click **Push** or **Pull** on a pair, review the preview window, and confirm.

Pairs are stored in `~/Library/Application Support/MacSync/pairs.json`. Host and user are stored in the app's preferences. Each Mac has its own settings.

**Typical flow:** finish at the mini → *Push* to the MacBook → work on the go → back home, on the MacBook *Push* to the mini (or on the mini *Pull*).

### What gets skipped

Always excluded: `.DS_Store`, `build/`, `Builds/` (JUCE), `DerivedData/`, `.build/`, `*.xcuserstate`, `cmake-build-*/`. Excluded paths are neither copied nor deleted on the target.

### What exactly runs

```
/usr/bin/rsync -a --itemize-changes --delete [--dry-run] --exclude=… \
  -e "/usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=5" \
  "/local/folder/" "user@host:'remote/folder/'"
```

The trailing slashes mean the folder's *contents* are mirrored into the target folder. The target folder is created if it's missing. Remote paths are single-quoted for the remote shell, so spaces and apostrophes are fine. `~/…` is sent as a path relative to the remote home folder. The full command and rsync's output are shown under "rsync output" in the preview window.

## Tests

`swift test` runs unit tests for command building and output parsing, plus end-to-end tests. These run the real `/usr/bin/rsync` with the app's exact arguments, using a fake `ssh` that runs the "remote" side in a temp folder. They cover push/pull, `--delete`, excludes, paths with spaces and apostrophes, and missing target folders, without needing Remote Login.
