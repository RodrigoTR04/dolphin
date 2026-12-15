# Dolphin settings export / import

Two standalone scripts that save Dolphin's settings into one archive and
restore them on another machine or after reinstalling the OS. They live in
their own folder, are not part of the build and don't modify any Dolphin
source file, so pulling upstream changes never conflicts with them.

## Usage

```sh
# Old machine (close Dolphin first for a complete snapshot)
./dolphin-export.sh                      # -> ./dolphin-settings-<host>-<date>.tar.gz
./dolphin-export.sh ~/backup.tar.gz      # or choose the file name

# New machine (Dolphin must be closed)
./dolphin-import.sh --dry-run ~/backup.tar.gz   # preview, writes nothing
./dolphin-import.sh ~/backup.tar.gz
./dolphin-import.sh --keep-places ~/backup.tar.gz   # keep this machine's Places panel
```

Machines may keep their standard folders in different places. One machine may
keep Desktop, Documents, Downloads, Music, Pictures, Videos, Templates and
Public on a second disk (`/mnt/data/Documents`, ...) while another uses the
defaults (`~/Documents`, ...). The export records where each folder is (from
`~/.config/user-dirs.dirs`) and the import maps paths inside those folders to
where the same folder is on the new machine, in both directions. The dry run lists the mappings under "Paths:" (when there are any).

Every import first saves the current settings to
`~/dolphin-settings-backups/before-import-<date>.tar.gz`. To undo, import that
file. An undo does not delete files the import *created* (because they didn't
exist before); settings removed from `kdeglobals`/`kiorc` may leave those files
empty. Both are harmless.

Run them as your normal user (not with sudo). Keep both scripts in the same
folder: the import uses the export script to make its backup.

Requirements: `bash`, GNU `tar`, `pgrep` (procps) and the KDE Frameworks 6
`kreadconfig6`/`kwriteconfig6` tools:

| Distro | Package with `kreadconfig6`/`kwriteconfig6` |
|---|---|
| Fedora, openSUSE | `kf6-kconfig` |
| Arch | `kconfig` |
| Debian, Ubuntu 24.10+, KDE neon | `libkf6config-bin` (not pulled in by `apt install dolphin`) |
| Alpine | `kconfig`, plus `apk add bash tar` |

Ubuntu/Kubuntu 24.04 ships only the KF5 tools and Dolphin 23.x; use a newer
release or KDE neon.

Flatpak Dolphin: run the scripts with `XDG_CONFIG_HOME`, `XDG_DATA_HOME` and
`XDG_STATE_HOME` pointing at `~/.var/app/org.kde.dolphin/config`, `.../data`
and `.../.local/state`. Close Dolphin's windows yourself (`kquitapp6` can't
reach the Flatpak), and note the Dolphin version check and upgrade steps use
the natively installed Dolphin, if any.

## What is saved

| Location | Contents | On import |
|---|---|---|
| `~/.config/dolphinrc` | Every option in Dolphin's Settings dialog, menubar, preview plugins, "don't ask again" answers, terminal panel shortcuts | Replaced; paths adapted |
| `~/.config/dolphin.kmessagebox` | "Don't ask again" answers (only used on systems without Plasma integration) | Replaced |
| `~/.config/dolphinpartrc` | "Select items matching" history | Replaced |
| `~/.config/kservicemenurc` | Enabled/disabled context-menu add-ons | Replaced |
| `~/.config/ktrashrc` | Trash size/age limits | Replaced; paths adapted |
| `~/.local/state/dolphinstaterc` | Window size (per screen resolution), toolbar/panel layout, filter bar, file dialog history | Replaced; paths adapted |
| `~/.local/state/UserFeedback.org.kde.dolphin` | Settings > User Feedback choices | Replaced |
| `~/.local/share/user-places.xbel` | Places panel (shared with all KDE file dialogs) | Replaced; paths adapted |
| `~/.local/share/kfile/bookmarks.xml`, `~/.local/share/dolphin/bookmarks.xml` | Bookmarks menu | Replaced; paths adapted |
| `~/.local/share/kxmlgui5/dolphin/`, `.../dolphinpart/` | Custom toolbars and keyboard shortcuts | Replaced |
| `~/.local/share/kio/servicemenus/` | Your own context-menu add-ons | Added; paths adapted; `.desktop` files made executable |
| `~/.local/share/dolphin/view_properties/` | View mode, sorting, hidden files, previews: the global style, special places (trash, search, recent) and folders outside your home or not writable | Merged |
| `~/.config/kdeglobals` (5 keys) | Preview size limits, remote folder thumbnails, preview plugins (fallback copy), "Delete" menu entry | Only these keys are set, or removed if the archive doesn't have them |
| `~/.config/kiorc` (6 keys) | Delete/trash/rename/hide confirmations, script launch behaviour | Same as above |
| `~/.config/kconf_updaterc` (Dolphin's entries only) | Which Dolphin settings upgrade steps the config has been through | See "Different Dolphin versions" |

Not saved: open tabs (session file), the per-site "Remote Charset" choice
(`kio_<protocol>rc`), single-click mode and theme (system-wide), Baloo search
indexing, Konsole profiles, default applications (`mimeapps.list`), the add-on
store's install records, the thumbnail cache.

## Things worth knowing

- **View settings live in extended attributes**, not file contents: the
  `view_properties/global` folder looks empty but carries
  `user.kde.fm.viewproperties#1`. The scripts use `tar --xattrs` and only carry
  `user.*` attributes (never SELinux labels). If a filesystem involved can't
  store them (some NFS/FUSE setups), the export stops and the import warns
  instead of silently dropping them. If you switch Dolphin to
  "remember display style for each folder", settings for ordinary folders in
  your home are stored on those folders themselves and travel with your files
  when you copy them with attributes (`rsync -X`, `tar --xattrs`,
  `cp --preserve=xattr`).
- **Different paths**: the standard folders (see Usage) and the home folder are
  rewritten wherever they appear as a plain path or in a `file:///` URL the way
  KDE writes them (with `%20` etc. inside URLs). As in KDE itself, a standard
  folder missing from `user-dirs.dirs` (or the whole file missing) counts as
  `~/Desktop`, `~/Documents`, ... (English names), and a folder set to `$HOME`
  maps to the home folder. Extra folders such as `XDG_PROJECTS_DIR` are mapped
  only if both machines define them; otherwise they follow the home folder.
  Other locations, e.g. a second disk's root or a Windows partition, are left
  as they are, as are non-`file` URLs (`fish://...`) and unusual spellings
  written by hand (`file://localhost/...`).
  Per-folder view settings for folders outside your home are keyed by a hash of
  the full path, so they only apply where those paths are the same.
- **Different Dolphin versions**: importing an archive from a *newer* Dolphin
  is refused (use `--force` to override; unknown options are ignored). If
  either side's Dolphin version is unknown (e.g. exported on a machine where
  `dolphin` wasn't in `PATH`), the check is skipped with a warning. From an
  *older* Dolphin it works like upgrading Dolphin in place: the archive records
  which of Dolphin's settings upgrade steps (`kconf_update`) its config has been
  through, and the import runs the missing ones. Upstream caveat: on KDE
  Frameworks 6 some old steps no longer do anything (e.g. the Details-mode
  padding rename), exactly as for an in-place upgrade.
- **Places and bookmarks are replaced, not merged**, because they are shared
  with all KDE apps. Entries for disks that don't exist on the new machine are
  harmless and don't show. Use `--keep-places` to keep the new machine's own
  Places panel.
- **`kdeglobals`/`kiorc` keys follow the archive**: a key the old machine never
  set is removed on the new one, so the new machine gets the same defaults.

## Keeping up with upstream

The only thing that can go stale is the list of files and keys at the top of
both scripts (keep the two lists identical). After a big Dolphin update,
check whether it stores something new:

```sh
# from the root of the Dolphin source checkout
git log -p --since="<last check>" -- 'src/**/*.kcfg' 'src/settings/*.upd' src/settings/
grep -rn 'openConfig\|openStateConfig\|QStandardPaths::\|KConfigBase::Global' src --include=*.cpp | grep -v /tests/
```

Then run the self-test (uses only fake home folders under
`~/.cache/dolphin-settings-tests`):

```sh
./tests/run-tests.sh
```
