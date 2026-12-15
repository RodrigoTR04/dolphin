#!/usr/bin/env bash
# dolphin-export.sh - save all Dolphin user settings into one portable archive.
#
# Usage: dolphin-export.sh [OUTPUT.tar.gz]
#
# Lives outside the Dolphin source tree on purpose: it only reads the user's
# config files, so upstream changes never conflict with it. If a future
# Dolphin release starts storing settings somewhere new, add the path to the
# lists below (and to the same lists in dolphin-import.sh).

set -euo pipefail
umask 077

FORMAT=1

# ---------------------------------------------------------------------------
# What gets exported. Paths are relative to the XDG base directories.
# Keep in sync with dolphin-import.sh.
# ---------------------------------------------------------------------------
CONFIG_FILES=(
    dolphinrc        # every option of the Settings dialog, menubar, preview plugins, "don't ask again" answers
    dolphinpartrc    # "Select items matching" history of the embedded Dolphin part
    kservicemenurc   # which context-menu add-ons are enabled
    ktrashrc         # trash size/age limits (Settings > Trash)
    dolphin.kmessagebox  # "don't ask again" answers on systems without Plasma integration
)
STATE_FILES=(
    dolphinstaterc   # window size per screen, toolbar/panel layout, filter bar, settings dialog size
    UserFeedback.org.kde.dolphin  # Settings > User Feedback choices
)
DATA_FILES=(
    user-places.xbel         # Places panel (shared with all KDE file dialogs)
    kfile/bookmarks.xml      # Bookmarks menu (preferred location)
    dolphin/bookmarks.xml    # Bookmarks menu (fallback location)
)
DATA_DIRS=(
    kxmlgui5/dolphin         # customised toolbars and keyboard shortcuts
    kxmlgui5/dolphinpart     # same, for the Dolphin part embedded in other apps
    kio/servicemenus         # user-installed context-menu add-ons
)
VIEW_PROPS_DIR=dolphin/view_properties   # view mode/sorting/hidden files; stored in user.* xattrs!

# Individual keys Dolphin's settings dialog writes into files shared with all
# of KDE. Only these keys are exported; the rest of those files is left alone.
# Format: file|group|key
SHARED_KEYS=(
    "kdeglobals|PreviewSettings|Plugins"       # fallback; Dolphin itself writes Plugins to dolphinrc
    "kdeglobals|PreviewSettings|MaximumSize"
    "kdeglobals|PreviewSettings|MaximumRemoteSize"
    "kdeglobals|PreviewSettings|EnableRemoteFolderThumbnail"
    "kdeglobals|KDE|ShowDeleteCommand"
    "kiorc|Confirmations|ConfirmTrash"
    "kiorc|Confirmations|ConfirmEmptyTrash"
    "kiorc|Confirmations|ConfirmDelete"
    "kiorc|Confirmations|ConfirmRenameFileType"
    "kiorc|Confirmations|ConfirmHide"
    "kiorc|Executable scripts|behaviourOnLaunch"
)

# Only user.* extended attributes are carried (never security.selinux etc.).
XATTR_OPTS=(--xattrs --xattrs-include='user.*')

# ---------------------------------------------------------------------------

die()  { printf 'dolphin-export: error: %s\n' "$*" >&2; exit 1; }
warn() { printf 'dolphin-export: warning: %s\n' "$*" >&2; }
info() { printf '%s\n' "$*"; }

usage() {
    cat <<EOF
Usage: $(basename "$0") [OUTPUT.tar.gz]

Saves all Dolphin settings into a single archive that dolphin-import.sh can
restore on another machine or after reinstalling the operating system.
Default output: ./dolphin-settings-<host>-<date>.tar.gz

Close Dolphin first for the most accurate snapshot: it saves some settings
(window layout, menubar) only when it quits.
EOF
}

xdg_dir() { # $1 = value of XDG_*_HOME (may be empty), $2 = default
    if [[ -n ${1:-} && ${1:0:1} == / ]]; then printf '%s' "$1"; else printf '%s' "$2"; fi
}

# Print the raw "key=value" lines for the wanted keys of one INI-style file,
# grouped under their [group] headers. $1 = file, $2 = newline-separated
# "group<TAB>key" pairs. Later duplicates win, like in KConfig.
extract_keys() {
    awk -v want="$2" '
        BEGIN {
            n = split(want, w, "\n")
            for (i = 1; i <= n; i++) { split(w[i], p, "\t"); keep[p[1] SUBSEP p[2]] = 1 }
        }
        { sub(/\r$/, "") }
        /^[ \t]*\[/ {
            line = $0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line)
            group = substr(line, 2, length(line) - 2)
            next
        }
        /^[ \t]*(#|$)/ { next }
        /=/ {
            key = $0; sub(/=.*/, "", key); sub(/^[ \t]+/, "", key); sub(/[ \t]+$/, "", key)
            base = key; sub(/\[\$[^]]*\]$/, "", base)   # drop KConfig flags like [$e]; keep locale keys distinct
            if ((group SUBSEP base) in keep) {
                if (!((group SUBSEP base) in seen)) { order[++count] = group SUBSEP base; seen[group SUBSEP base] = 1 }
                value[group SUBSEP base] = $0
            }
        }
        END {
            for (g = 1; g <= count; g++) {
                split(order[g], gk, SUBSEP)
                if (!(gk[1] in printed)) {
                    groups[++ng] = gk[1]; printed[gk[1]] = 1
                }
            }
            for (i = 1; i <= ng; i++) {
                if (i > 1) print ""
                print "[" groups[i] "]"
                for (g = 1; g <= count; g++) {
                    split(order[g], gk, SUBSEP)
                    if (gk[1] == groups[i]) print value[order[g]]
                }
            }
        }
    ' "$1"
}

ini_get() { # $1 file, $2 group, $3 key -> raw value of the last occurrence
    awk -v g="$2" -v k="$3" '
        { sub(/\r$/, "") }
        /^[ \t]*\[/ { line = $0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line); cur = substr(line, 2, length(line) - 2); next }
        cur == g && index($0, "=") {
            key = $0; sub(/=.*/, "", key); sub(/^[ \t]+/, "", key); sub(/[ \t]+$/, "", key)
            if (key == k) { v = $0; sub(/^[^=]*=/, "", v); found = v }
        }
        END { if (found != "") print found }
    ' "$1" 2>/dev/null || true
}

# Print "NAME<TAB>/absolute/path" for each XDG user folder (Desktop, Documents,
# Downloads, ...) configured in a user-dirs.dirs file. $1 file, $2 its home.
read_user_dirs() {
    [[ -f $1 ]] || return 0
    local line name raw value i c
    local re='^[[:space:]]*XDG_([A-Z0-9_]+)_DIR="(([^"\\]|\\.)*)"[[:space:]]*(#.*)?$'
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        [[ $line =~ $re ]] || continue
        name=${BASH_REMATCH[1]} raw=${BASH_REMATCH[2]} value=""
        for ((i = 0; i < ${#raw}; i++)); do   # undo shell escaping (\" \\ \$ \`)
            c=${raw:i:1}
            if [[ $c == \\ ]]; then i=$((i + 1)); c=${raw:i:1}; fi
            value+=$c
        done
        [[ ${raw:0:5} == '$HOME' ]] && value=$2${value:5}
        [[ $value == /* && $value != *[[:cntrl:]]* ]] || continue
        while [[ $value == */ && $value != / ]]; do value=${value%/}; done
        printf '%s\t%s\n' "$name" "$value"
    done < "$1"
}

main() {
    local output=""
    while (($#)); do
        case $1 in
            -h|--help) usage; exit 0 ;;
            -*) die "unknown option: $1 (see --help)" ;;
            *) [[ -z $output ]] || die "only one output file may be given"; output=$1 ;;
        esac
        shift
    done

    : "${HOME:?HOME is not set}"
    local host; host=$(hostname -s 2>/dev/null || uname -n)
    local stamp; stamp=$(date +%Y%m%d-%H%M%S)
    [[ -n $output ]] || output="$PWD/dolphin-settings-${host}-${stamp}.tar.gz"
    [[ $output == /* ]] || output="$PWD/$output"
    [[ -d $(dirname "$output") ]] || die "output directory does not exist: $(dirname "$output")"
    [[ ! -e $output ]] || die "refusing to overwrite existing file: $output"

    ((EUID != 0)) || die "run this as your normal user, not as root or with sudo"
    tar --version 2>/dev/null | grep -q 'GNU tar' || die "GNU tar is required (BusyBox/bsdtar cannot carry the extended attributes Dolphin uses)"
    command -v pgrep >/dev/null || warn "pgrep not found (package procps); cannot check whether Dolphin is running"

    local config_home data_home state_home cache_home
    config_home=$(xdg_dir "${XDG_CONFIG_HOME:-}" "$HOME/.config")
    data_home=$(xdg_dir "${XDG_DATA_HOME:-}" "$HOME/.local/share")
    state_home=$(xdg_dir "${XDG_STATE_HOME:-}" "$HOME/.local/state")
    cache_home=$(xdg_dir "${XDG_CACHE_HOME:-}" "$HOME/.cache")

    if pgrep -u "$(id -u)" -x dolphin >/dev/null 2>&1; then
        warn "Dolphin is running; settings it has not saved yet (window layout, menubar) will be missing. Close it for a complete export."
    fi

    # Stage next to the user's files (not /tmp) so user.* xattrs are supported.
    mkdir -p "$cache_home" || die "cannot create $cache_home"
    work=$(mktemp -d "$cache_home/dolphin-export.XXXXXX") || die "cannot create a temporary folder in $cache_home"
    trap 'rm -rf -- "$work"' EXIT
    local stage="$work/dolphin-settings"
    mkdir -p "$stage/config" "$stage/state" "$stage/data" "$stage/shared"

    local count=0 rel

    copy_one() { # $1 source root, $2 relative path, $3 stage subdir
        local src="$1/$2" dst="$stage/$3/$2"
        [[ -f $src ]] || return 0
        mkdir -p "$(dirname "$dst")"
        cp -pL -- "$src" "$dst"
        info "  + $3/$2"
        count=$((count + 1))
    }

    info "Exporting Dolphin settings..."
    for rel in "${CONFIG_FILES[@]}"; do copy_one "$config_home" "$rel" config; done
    for rel in "${STATE_FILES[@]}"; do copy_one "$state_home" "$rel" state; done
    for rel in "${DATA_FILES[@]}"; do copy_one "$data_home" "$rel" data; done
    local dir f
    for dir in "${DATA_DIRS[@]}"; do
        [[ -d $data_home/$dir ]] || continue
        while IFS= read -r -d '' f; do
            copy_one "$data_home" "${f#"$data_home"/}" data
        done < <(find -L "$data_home/$dir" -type f -print0 | sort -z)
    done

    # View properties: the settings live in user.* extended attributes on the
    # directories (fallback: .directory files), so copy them with tar --xattrs.
    if [[ -d $data_home/$VIEW_PROPS_DIR ]]; then
        mkdir -p "$stage/data/$(dirname "$VIEW_PROPS_DIR")"
        tar -C "$data_home/$(dirname "$VIEW_PROPS_DIR")" "${XATTR_OPTS[@]}" -cf - "$(basename "$VIEW_PROPS_DIR")" \
            | tar -C "$stage/data/$(dirname "$VIEW_PROPS_DIR")" "${XATTR_OPTS[@]}" -xf - 2>"$work/tar.err" \
            || die "could not copy $data_home/$VIEW_PROPS_DIR: $(cat "$work/tar.err")"
        # GNU tar only warns (exit 0) when it cannot set an extended attribute.
        if grep -q 'xattr' "$work/tar.err"; then
            die "$cache_home does not support extended attributes, so view settings would be lost. Run with XDG_CACHE_HOME set to a folder on a normal Linux filesystem (ext4, btrfs, xfs)."
        fi
        local n; n=$(find "$stage/data/$VIEW_PROPS_DIR" -mindepth 1 -maxdepth 2 | wc -l)
        info "  + data/$VIEW_PROPS_DIR ($n entries)"
        count=$((count + 1))
    fi

    # Shared KDE files: only the keys Dolphin itself writes.
    local file entry group key want
    for file in kdeglobals kiorc; do
        [[ -f $config_home/$file ]] || continue
        want=""
        for entry in "${SHARED_KEYS[@]}"; do
            IFS='|' read -r f group key <<<"$entry"
            [[ $f == "$file" ]] || continue
            want+="${group}"$'\t'"${key}"$'\n'
        done
        extract_keys "$config_home/$file" "${want%$'\n'}" > "$stage/shared/$file"
        if [[ -s $stage/shared/$file ]]; then
            info "  + shared/$file ($(grep -c '=' "$stage/shared/$file") keys)"
            count=$((count + 1))
        else
            rm -f -- "$stage/shared/$file"
        fi
    done

    # Which of Dolphin's kconf_update upgrade steps this config has already
    # been through, so the import can run exactly the missing ones.
    if [[ -f $config_home/kconf_updaterc ]]; then
        awk '
            { sub(/\r$/, "") }
            /^[ \t]*\[/ { keep = ($0 ~ /^[ \t]*\[dolphin_[^]]*\.upd\][ \t]*$/); if (keep) { if (n++) print ""; print } ; next }
            keep && /^[ \t]*done[ \t]*=/ { line = $0; sub(/^[ \t]*done[ \t]*=[ \t]*/, "", line); gsub(/[ \t]*,[ \t]*/, ",", line); print "done=" line }
        ' "$config_home/kconf_updaterc" > "$stage/shared/kconf_updaterc"
        [[ -s $stage/shared/kconf_updaterc ]] || rm -f -- "$stage/shared/kconf_updaterc"
    fi

    local dolphin_version=""
    if command -v dolphin >/dev/null; then
        dolphin_version=$(QT_QPA_PLATFORM=offscreen timeout 20 dolphin --version 2>/dev/null | awk '$1 == "dolphin" { print $2; exit }' || true)
    fi
    local config_version=""
    [[ -f $stage/config/dolphinrc ]] && config_version=$(ini_get "$stage/config/dolphinrc" General Version)

    cat > "$stage/manifest.txt" <<EOF
format=$FORMAT
exported_at=$(date -Iseconds)
host=$host
home=$HOME
dolphin_version=$dolphin_version
config_version=$config_version
EOF
    # Where this machine keeps Desktop, Documents, Downloads, ... so the import
    # can map them to wherever the other machine keeps them.
    local user_dirs_name user_dirs_path
    while IFS=$'\t' read -r user_dirs_name user_dirs_path; do
        printf 'userdir_%s=%s\n' "$user_dirs_name" "$user_dirs_path" >> "$stage/manifest.txt"
    done < <(read_user_dirs "$config_home/user-dirs.dirs" "$HOME")

    tar -C "$work" "${XATTR_OPTS[@]}" -czf "$work/archive.tar.gz" dolphin-settings
    mv -- "$work/archive.tar.gz" "$output"

    if ((count == 0)); then
        warn "no Dolphin settings were found; the archive only contains a manifest (all defaults)."
    fi
    info "Saved $count item(s) from Dolphin ${dolphin_version:-(version unknown)} to:"
    info "  $output"
}

work=""
main "$@"
