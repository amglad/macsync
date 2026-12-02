# macsync

A small personal menu bar app to keep project folders in sync between two Macs, such as a Mac mini at home and a MacBook Pro you take with you.

You choose the direction every time, from either Mac:

- **Push (this Mac → other):** make the other Mac's folder match this one.
- **Pull (other → this Mac):** make this Mac's folder match the other one.

Every sync starts with a **dry run**. The preview lists what will be created, changed and **deleted**, with counts, and nothing is touched until you click **Push Now** / **Pull Now**. Under the hood it runs Apple's built-in `/usr/bin/rsync` over Apple's built-in `/usr/bin/ssh`. macsync installs nothing else.

It's meant for carrying **uncommitted work** between machines. `.git/`, `.env` and other untracked files are synced on purpose. Build output is skipped.

> ⚠️ **The target side is overwritten.** A push makes the other Mac's folder an exact mirror of this one (and a pull does the reverse). Files that exist only on the target are **deleted**, and target files that differ are replaced, even if they're newer. Always read the preview, and untick "Delete … items" if you're not sure. This is a mirror, not a two-way merge: if you changed the same folder on both Macs since the last sync, pick one side, or commit/stash first. Keep Time Machine on as a safety net.

## Requirements

- macOS 14 or newer on both Macs. Tested with the `openrsync` that ships with current macOS.
- Xcode installed, needed to build. The build script uses `/Applications/Xcode.app` automatically.
- The same username on both Macs is simplest; the user is configurable.

## Build & install (on each Mac)

```bash
git clone https://github.com/amglad/macsync.git ~/Projects/macsync
cd ~/Projects/macsync
scripts/build-app.sh --install   # builds macsync.app, copies it to /Applications and opens it
```

After that, to install or update, just double-click **Install or Update macsync.command** in the repo folder in Finder. It pulls the latest `main` (skipped if you have local edits or are on another branch), builds, and reinstalls the app. Your pairs, settings and keys are untouched.

macsync opens its window when it starts and lives in the ⟳ menu bar icon afterwards. To start it at login, add it in **System Settings › General › Login Items**.

The app icon is drawn by `scripts/make-icon.swift`. Run `swift scripts/make-icon.swift` to regenerate `Resources/AppIcon.icns` and `docs/icon-preview.png`.

For development: `swift build`, `swift test`, `swift run MacSync`. If `xcode-select` points at Command Line Tools, prefix those commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

## Security: how macsync uses SSH

### In plain language

- Each Mac gets **its own macsync key** (`~/.ssh/macsync_ed25519`), separate from any other SSH key. macsync uses only that key, never passwords and never other keys.
- Each Mac lets the **other Mac's** macsync key in, but **locked down**:
  - The key's line in `~/.ssh/authorized_keys` starts with `restrict,command="…rsync-only.sh"`. `restrict` turns off terminals and port, agent and X11 forwarding. `command=` means that whatever the other Mac asks to run, macOS runs macsync's guard script instead.
  - The guard (`~/.macsync/rsync-only.sh`, source in [`scripts/rsync-only.sh`](scripts/rsync-only.sh)) only lets **rsync** run, only with a short list of safe options, and only on folders you've **explicitly allowed** on that Mac.
- The allow list (`~/.macsync/allowed-folders`) **starts empty**, so nothing is allowed. You add specific project folders, for example `~/capture` on the MacBook and `~/Projects/capture` on the mini. Broad entries are refused: `/`, your home folder, `/Users`, `/Volumes`, a whole drive, `~/.ssh`, `~/Library`.

**What the key CAN do:** read and write files inside the allowed folders, with rsync, which is exactly what Push and Pull need.

**What the key CAN'T do:**
- open a shell or a terminal, or run any other program (`ls`, `id`, `bash`, scripts…)
- reach any folder that isn't on the allow list. `..` tricks and symlinks that lead outside an allowed folder are refused after resolving the real path.
- use rsync options that follow links outside a folder or run other programs (`-L`, `--rsync-path`, `-e`, `--files-from`…)
- inject commands with `;`, `|`, `&&`, `$( )`, backticks or newlines. The request is never given to a shell.
- forward ports or reach anything else on the network

Every allowed or refused request is logged in `~/.macsync/guard.log`.

**Honest limits:** nothing is 100% secure. Within allowed folders, the key can overwrite or delete files, which is what syncing means; Time Machine covers mistakes. Anything already running as you on a Mac, such as malware or an AI agent with shell access, could use that Mac's macsync key, but it would get only the access above, not a shell on the other Mac. The guard relies on rsync itself behaving correctly inside the allowed folders.

### Setup, step by step

Both Macs push and pull, so each Mac does the **client** part (its own key) and the **server** part (accepting the other Mac's key). Below, "MacBook" and "mini" can be swapped. Do the same in both directions.

**1. On both Macs: build and install macsync** (see above).

**2. On both Macs: create macsync's key**

```bash
cd ~/Projects/macsync
scripts/setup-ssh.sh client
```

It asks for a passphrase. Setting one is recommended: it's saved in your macOS keychain, so macsync can use the key without asking. The command prints a line starting with `ssh-ed25519 …`. That's the **public** key: it isn't secret and can't be used by itself. Copy it to the other Mac with AirDrop, Notes or Messages.

If you have Homebrew's OpenSSH installed, plain `ssh-add` is Homebrew's version, which doesn't support the keychain. macsync and the setup script always use Apple's `/usr/bin/ssh-add`. To unlock the key by hand (it's saved in the keychain, so this is needed once):

```bash
/usr/bin/ssh-add --apple-use-keychain ~/.ssh/macsync_ed25519
/usr/bin/ssh-add -l      # should list macsync@<this Mac>
```

**3. On the mini: accept the MacBook's key** (and on the MacBook, accept the mini's key)

```bash
scripts/setup-ssh.sh server 'ssh-ed25519 AAAA… macsync@MacBook'
```

This installs the guard in `~/.macsync/`, backs up `~/.ssh/authorized_keys`, and adds the key with the `restrict,command=…` lock. Running it again is safe. It never touches system files.

**4. On each Mac: allow specific folders**

In macsync › Settings › **Allowed folders on this Mac**, click **Add folder…** (and **Remove** to take one away). Or from Terminal:

```bash
scripts/setup-ssh.sh allow ~/Projects/capture    # on the mini
scripts/setup-ssh.sh allow ~/capture             # on the MacBook
scripts/setup-ssh.sh list
scripts/setup-ssh.sh disallow ~/Projects/capture
```

**5. On each Mac: the steps that need you (macsync never does these itself)**

`scripts/setup-ssh.sh sudo-steps` prints these again.

- **Remote Login, for your user only:** System Settings › General › Sharing › **Remote Login** → on. Click ⓘ → *Allow access for: Only these users* → only your user. Leave "Allow full disk access for remote users" off.
- **Turn off password logins over SSH** (keys only):
  ```bash
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' | sudo tee /etc/ssh/sshd_config.d/100-macsync.conf
  ```
  Then turn Remote Login off and on again. This affects **all** SSH logins to that Mac: only keys in `~/.ssh/authorized_keys` will work. It doesn't affect screen sharing, file sharing, or logging in at the Mac.
  To undo: `sudo rm /etc/ssh/sshd_config.d/100-macsync.conf`, then toggle Remote Login again.

**6. Check it**

In macsync › Settings › **Test connection**, you should see **"Connected. Locked down: rsync only ✓"**, plus a line for each pair saying whether the other Mac allows that folder. If you see **"Warning: this key has FULL shell access"**, the key was added without the guard; re-run step 3 on the other Mac.

From Terminal:

```bash
scripts/setup-ssh.sh test mitchglad@Mitchs-Mac-mini.local ~/Projects/capture
scripts/setup-ssh.sh status    # this Mac's key, guard, authorized_keys and allow list
```

The first connection to a Mac records its identity (host key). If that identity ever changes, ssh refuses to connect.

### Keeping the guard up to date

"Install or Update macsync.command" also refreshes this Mac's installed guard (`~/.macsync/rsync-only.sh`) from the repo. To do it by hand, run `scripts/setup-ssh.sh update-guard`.

### Revoking access

Any of these, on the Mac you want to protect:

- **Turn off Remote Login** (System Settings › General › Sharing). This blocks everything immediately.
- **Remove the other Mac's key:** delete the line containing `rsync-only.sh` from `~/.ssh/authorized_keys`. Backups are next to it as `authorized_keys.macsync-backup-*`.
- **Remove a folder:** untick it in macsync, or run `scripts/setup-ssh.sh disallow <folder>`.
- **Lost MacBook:** on the mini, remove the MacBook's key line, or turn off Remote Login.

### Using it away from home (Tailscale)

Install Tailscale on both Macs and use the mini's Tailscale name (e.g. `mac-mini` or `mac-mini.tailXXXX.ts.net`) as the host in macsync. It works at home too. Everything above still applies, and Tailscale adds its own encryption and limits who can reach the Mac at all. Optionally, use Tailscale's access controls to allow only your MacBook to reach the mini on port 22. Make sure the mini doesn't sleep (System Settings › Energy).

## Using it

macsync opens as a normal window when you start it. Afterwards it stays in the menu bar: click the ⟳ icon › **Open macsync**. A Dock icon shows while a window is open, and closing the window doesn't quit the app (use the menu bar icon › **Quit macsync**).

One-time setup on each Mac: menu bar icon › **Settings…**. Set **Host** to the other Mac's name (e.g. `iron.local`, shown on that Mac under System Settings › General › Sharing › Local hostname) and **User**, then click **Test connection**.

Each sync is a one-off; nothing has to be saved first:

1. **Folder on this Mac:** click **Choose…** or drop a folder from Finder onto the field.
2. **Folder on the other Mac:** type its path (`~` works, e.g. `~/Projects/capture`). The clock menu next to it lists recently used folders and "Same path as this Mac's folder".
3. Click **Push this Mac → other** or **Pull other → this Mac**. A preview sheet opens on the window.
4. Review the preview and confirm. Progress and the result appear in the same sheet.

The other Mac only accepts folders it has allowed. On each Mac, manage them under **Settings › Allowed folders on this Mac** (**Add folder…** / **Remove**). If you sync a folder the other Mac hasn't allowed, macsync says so and tells you to add it there. **Test connection** also checks whether the folder typed in the window is allowed.

The last 5 folder combinations you synced appear under **Recent**; click one to fill in both fields. Forget one with ×, or all with **Clear**. They're kept in `~/Library/Application Support/MacSync/pairs.json`. Host and user are kept in the app's preferences. Each Mac has its own.

### When a folder isn't allowed yet

If you push to or pull from a folder the other Mac hasn't allowed, nothing is synced. Instead:

- **On the other Mac**, macsync shows a prompt: *"iron wants to push to “~/Sound Library/…” on this Mac."* There's also a notification. You can choose **Allow this folder** (or **Create folder and allow** if it doesn't exist yet), **Allow a parent folder…** (e.g. `~/Sound Library`), **Deny**, or **Decide later**.
- **On this Mac**, the preview sheet shows *"Waiting for approval on …"*. It re-checks every 5 seconds for 2 minutes and continues to the preview as soon as the folder is allowed. **Try again** re-checks immediately.

Only the person at the receiving Mac can approve a request. A request is just a note in `~/.macsync/requests.tsv` written by the guard, and it grants nothing by itself. Requests are only recorded for folders that could be allowed: never for `~`, `/`, `~/.ssh`, `~/Library`, whole drives, `..` tricks, or other refused commands. Only the 20 most recent requests are kept.

macsync has to be running on the receiving Mac to show the prompt. To keep it running, turn on **Open macsync at login** in Settings (off by default).

**Parent folders cover everything inside them.** Allowing `~/Projects` lets the other Mac sync `~/Projects/anything/at/any/depth`, and each entry in the list says "Includes all subfolders".

### Git repos: "Git changes only"

When the folder on this Mac is a git repo, the window shows a **Git changes only / Whole folder** switch. It's set to **Git changes only** by default, and that mode syncs what `git status` would show:

- **Skips** every `.git` folder (the repo and any submodules) and everything your `.gitignore` files ignore, such as build output, `_cmake version`, and downloaded dependencies.
- **Compares by content** (`rsync --checksum`). Two separate clones have different file dates, so a date check would flag almost every file. With content comparison, only files that actually differ show up.
- **Includes** everything git includes: tracked files even when an ignore rule matches them, `!negation` rules, and submodule files. It builds the rules from `git ls-files` and checks them against what rsync would send.
- **Shows which commit each Mac is on.** The preview says *"Both on main @ a1b2c3d ✓"*, or warns when the branch or commit differs. Commit, push and pull in git first, so only your uncommitted changes move.

Typical use: both Macs on the same commit, a handful of edited or new files on one, push or pull them in seconds. Deletions still apply: a working file that exists only on the target is listed as **Deleted**. **Whole folder** syncs everything, the way macsync worked before.

### Looking at changes before you sync

The preview shows the file list on the left and a **diff** on the right, like GitHub Desktop. Click a file, or use **↑ / ↓**, to see its line changes: removed lines in red, added lines in green, with line numbers. The diff shows what the target will become, so a new file is all green and a file being deleted is all red. The other Mac's copy of that one file is fetched read-only through the rsync-only lock into a temporary folder that's deleted right after.

- Only code and text files get a diff (Swift, C/C++, headers, CMake, JSON, Markdown, .jucer, project files, and so on). Audio, images, plugins and other binaries just show their size.
- Files over 2 MB, or diffs over 5,000 lines, show a note instead.
- The diff uses the **Commit Mono** font if it's installed, and the system monospaced font otherwise.
- **Skip a file:** untick it in the list, or tick "Skip this file" above its diff. Skipped files are left exactly as they are on both Macs: not copied, and not deleted. The counts and sizes update to match.

### Large folders (e.g. a sound library)

- rsync compares each file's size and modified date, and only copies files that differ. With a 180 GB library and a few GB of changes, only those few GB are sent. Scanning time depends on the number of files, not their size. It runs twice: once for the preview, once for the sync.
- The preview shows totals, e.g. **"4.3 GB to copy · 1.1 GB to delete"**, and sizes per file. Progress during the sync is shown in GB.
- **Big-deletion check:** if a sync would delete more than 100 items, or more than 10% of the target (and at least 5 items), the preview shows a red warning. **Push/Pull Now** stays disabled until you tick **"I understand N items will be deleted"**. This catches pushing from an incomplete or wrong folder, which would otherwise wipe the other copy.
- **External drives:** you can allow a folder on a drive, e.g. `/Volumes/Samples/Library` (a whole drive can't be allowed). If the drive isn't plugged in, macsync refuses with "the “Samples” drive isn't connected". This happens on this Mac before anything runs, and on the other Mac in the guard. So nothing gets written into a stray `/Volumes/...` folder on the internal disk.
- For a very large first copy, use Ethernet or a Thunderbolt cable between the Macs, or copy with an external drive first. Keeping modified dates intact (Finder copies do) lets macsync skip those files afterwards.

### What gets skipped

Always excluded: `.DS_Store`, `build/`, `Builds/` (JUCE), `DerivedData/`, `.build/`, `*.xcuserstate`, `cmake-build-*/`. Excluded paths are neither copied nor deleted on the target.

### What exactly runs

```
/usr/bin/rsync -a --out-format="%i %l %n" --delete [--dry-run --stats] --exclude=… \
  -e "/usr/bin/ssh -i ~/.ssh/macsync_ed25519 -o IdentitiesOnly=yes -o BatchMode=yes \
      -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o UseKeychain=yes \
      -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5" \
  "/local/folder/" "user@host:'remote/folder/'"
```

The trailing slashes mean the folder's *contents* are mirrored into the target folder, and the target folder is created if it's missing. The full command and rsync's output are shown under "rsync output" in the preview window.

## Tests

`swift test` runs 20 tests:
- Command building and output parsing.
- End-to-end runs of the real `/usr/bin/rsync` with the app's exact arguments, through the real guard script. A fake `ssh` sets `SSH_ORIGINAL_COMMAND` the way sshd's `command=` does.
- Allowed push and pull, a subfolder of an allowed folder, and folders outside the allow list.
- `..` and symlink escapes, `~/.ssh`, and arbitrary commands (`ls`, `id`, `bash`, `sh -c`).
- Shell-metacharacter injection, using a canary file that must never be created.
- Dangerous rsync options, the allow-list rules, and Test connection's "locked down / full shell" detection.
