#!/usr/bin/env bash
# dolphin-import.sh - restore Dolphin settings saved by dolphin-export.sh.
#
# Usage: dolphin-import.sh [--dry-run] [--force] [--keep-places] ARCHIVE.tar.gz
#
# Lives outside the Dolphin source tree on purpose: it only writes the user's
# config files, so upstream changes never conflict with it.

set -euo pipefail
umask 022

FORMAT=1
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# ---------------------------------------------------------------------------
# What may be imported. Keep in sync with dolphin-export.sh. Only these paths
# are copied out of the archive; archives containing symlinks are refused.
# ---------------------------------------------------------------------------
CONFIG_FILES=(dolphinrc dolphinpartrc kservicemenurc ktrashrc dolphin.kmessagebox)
STATE_FILES=(dolphinstaterc UserFeedback.org.kde.dolphin)
DATA_FILES=(user-places.xbel kfile/bookmarks.xml dolphin/bookmarks.xml)
DATA_DIRS=(kxmlgui5/dolphin kxmlgui5/dolphinpart kio/servicemenus)
VIEW_PROPS_DIR=dolphin/view_properties
SHARED_KEYS=(
    "kdeglobals|PreviewSettings|Plugins"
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
XATTR_OPTS=(--xattrs --xattrs-include='user.*')

# ---------------------------------------------------------------------------

die()  { printf 'dolphin-import: error: %s\n' "$*" >&2; exit 1; }
warn() { printf 'dolphin-import: warning: %s\n' "$*" >&2; }
info() { printf '%s\n' "$*"; }

usage() {
    cat <<EOF
Usage: $(basename "$0") [--dry-run] [--force] [--keep-places] ARCHIVE.tar.gz

Restores Dolphin settings saved by dolphin-export.sh.

  --dry-run       show what would change, write nothing
  --force         import even if the archive comes from a newer Dolphin than
                  the one installed here
  --keep-places   keep this machine's Places panel instead of the archive's

Paths are adapted to this machine: the home folder, and the standard folders
(Desktop, Documents, Downloads, ...) wherever each machine keeps them, as set in
~/.config/user-dirs.dirs on both sides.

Dolphin must be closed. Before writing anything, the current settings are
saved with dolphin-export.sh to ~/dolphin-settings-backups/ so the import can
be undone by importing that backup. Files the archive does not contain are
left untouched.
EOF
}

xdg_dir() {
    if [[ -n ${1:-} && ${1:0:1} == / ]]; then printf '%s' "$1"; else printf '%s' "$2"; fi
}

ini_has() { # $1 file, $2 group, $3 key -> exit 0 if the key is present (KConfig format)
    [[ -f $1 ]] || return 1
    awk -v g="$2" -v k="$3" '
        { sub(/\r$/, "") }
        /^[ \t]*\[/ { line = $0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line); cur = substr(line, 2, length(line) - 2); next }
        cur == g && index($0, "=") {
            key = $0; sub(/=.*/, "", key); sub(/^[ \t]+/, "", key); sub(/[ \t]+$/, "", key)
            sub(/\[\$[^]]*\]$/, "", key)   # drop KConfig flags like [$e]; keep locale keys distinct
            if (key == k) found = 1
        }
        END { exit !found }
    ' "$1"
}

manifest_get() { grep -m1 "^$2=" "$1" | tr -d '\r' | cut -d= -f2- || true; }

url_encode() { # percent-encode like QUrl does for file:// paths (keeps / and unreserved chars)
    local LC_ALL=C s=$1 out="" c i
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}
        case $c in
            [a-zA-Z0-9/._~!\$\&\'\(\)*+,\;=:@-]) out+=$c ;;
            *) out+=$(printf '%%%02X' "'$c") ;;
        esac
    done
    printf '%s' "$out"
}

version_lt() { # $1 < $2 (dotted versions)
    [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1) == "$1" ]]
}

regex_escape() { printf '%s' "$1" | sed 's/[][\.|$(){}?+*^]/\\&/g'; }
replacement_escape() { printf '%s' "$1" | sed 's/[\&]/\\&/g'; }

# Replace old paths with new ones in a text file, only where the old path is
# a whole path component (so /home/ann does not touch /home/anna). Inside
# file:// URLs the new path is written URL-encoded (space -> %20).
# Arguments: FILE OLD1 NEW1 [OLD2 NEW2 ...], most specific (longest) first.
rewrite_paths() {
    local file=$1; shift
    local d=$'\001' tab=$'\t' cr=$'\r' any url after
    any="(^|[=\"'<>[({|, ;:${tab}]|file://)"
    url="(file://)"
    after="([]/\"'<>)}#?|, ;:${tab}${cr}]|\$)"
    # Every match is first replaced by a numbered mark (twice, so adjacent ones
    # like "/old:/old" are caught); marks become the new paths at the very end,
    # so nothing is ever rewritten twice.
    local -a prog=() fin=()
    local n=0 old new old_enc new_enc m_plain m_enc pass
    while (($# >= 2)); do
        old=$1 new=$2; shift 2; n=$((n + 1))
        old_enc=$(url_encode "$old"); new_enc=$(url_encode "$new")
        m_plain=$'\002'"p$n"$'\003'; m_enc=$'\002'"e$n"$'\003'
        prog+=(-e "s${d}${url}$(regex_escape "$old_enc")${after}${d}\\1${m_enc}\\2${d}g")
        prog+=(-e "s${d}${url}$(regex_escape "$old")${after}${d}\\1${m_enc}\\2${d}g")
        for pass in 1 2; do
            prog+=(-e "s${d}${any}$(regex_escape "$old")${after}${d}\\1${m_plain}\\2${d}g")
            if [[ $old_enc != "$old" ]]; then
                prog+=(-e "s${d}${any}$(regex_escape "$old_enc")${after}${d}\\1${m_enc}\\2${d}g")
            fi
        done
        fin+=(-e "s${d}${m_enc}${d}$(replacement_escape "$new_enc")${d}g")
        fin+=(-e "s${d}${m_plain}${d}$(replacement_escape "$new")${d}g")
    done
    ((n)) || return 0
    sed -E -i "${prog[@]}" "${fin[@]}" "$file"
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

check_dest() { # refuse unusable destinations before anything is written
    local p=$1 dir
    if [[ -e $p || -L $p ]]; then
        [[ -f $p ]] || die "$p exists but is not a regular file; move it away and try again (nothing was written)"
        [[ -w $p ]] || die "$p is not writable (nothing was written)"
        return 0
    fi
    dir=$(dirname "$p")
    while [[ ! -e $dir && $dir != / ]]; do dir=$(dirname "$dir"); done
    [[ -d $dir && -w $dir ]] || die "cannot create $p: $dir is not a writable folder (nothing was written)"
}

dolphin_running_check() {
    if pgrep -u "$(id -u)" -x dolphin >/dev/null 2>&1; then
        die "Dolphin is running. Close all Dolphin windows first; if 'pgrep -a dolphin' still lists it (background helper), run: pkill -x dolphin. Dolphin saves its settings when it quits and would overwrite the import."
    fi
}

find_kconf_update() {
    local c
    for c in /usr/libexec/kf6/kconf_update /usr/lib/kf6/kconf_update /usr/lib64/kf6/kconf_update \
             /usr/lib/x86_64-linux-gnu/libexec/kf6/kconf_update /usr/lib/aarch64-linux-gnu/libexec/kf6/kconf_update \
             /usr/lib/libexec/kf6/kconf_update /usr/lib64/libexec/kf6/kconf_update \
             /usr/lib/*/libexec/kf6/kconf_update /usr/libexec/kconf_update; do
        [[ -x $c ]] && { printf '%s' "$c"; return 0; }
    done
    command -v kconf_update || return 1
}

main() {
    local dry_run=0 force=0 keep_places=0 archive=""
    while (($#)); do
        case $1 in
            -h|--help) usage; exit 0 ;;
            -n|--dry-run) dry_run=1 ;;
            -f|--force) force=1 ;;
            --keep-places) keep_places=1 ;;
            -*) die "unknown option: $1 (see --help)" ;;
            *) [[ -z $archive ]] || die "only one archive may be given"; archive=$1 ;;
        esac
        shift
    done
    [[ -n $archive ]] || { usage >&2; exit 2; }
    : "${HOME:?HOME is not set}"
    [[ -f $archive ]] || die "archive not found: $archive"
    [[ $archive == /* ]] || archive="$PWD/$archive"

    local tool
    ((EUID != 0)) || die "run this as your normal user, not as root or with sudo"
    for tool in tar kreadconfig6 kwriteconfig6; do
        command -v "$tool" >/dev/null || die "$tool is required (see README: KDE Frameworks 6 kconfig tools)"
    done
    command -v pgrep >/dev/null || die "pgrep is required to check that Dolphin is closed (package procps)"
    tar --version 2>/dev/null | grep -q 'GNU tar' || die "GNU tar is required (BusyBox/bsdtar cannot carry the extended attributes Dolphin uses)"
    [[ -x $SCRIPT_DIR/dolphin-export.sh ]] || die "dolphin-export.sh must be next to this script (it makes the backup)"

    dolphin_running_check

    local config_home data_home state_home cache_home
    config_home=$(xdg_dir "${XDG_CONFIG_HOME:-}" "$HOME/.config")
    data_home=$(xdg_dir "${XDG_DATA_HOME:-}" "$HOME/.local/share")
    state_home=$(xdg_dir "${XDG_STATE_HOME:-}" "$HOME/.local/state")
    cache_home=$(xdg_dir "${XDG_CACHE_HOME:-}" "$HOME/.cache")

    mkdir -p "$cache_home" || die "cannot create $cache_home"
    work=$(mktemp -d "$cache_home/dolphin-import.XXXXXX") || die "cannot create a temporary folder in $cache_home"
    trap 'rm -rf -- "$work"' EXIT

    tar -C "$work" "${XATTR_OPTS[@]}" -xzf "$archive" 2>"$work/tar.err" || die "cannot read archive: $archive"
    # GNU tar only warns (exit 0) when it cannot set an extended attribute.
    if grep -q 'xattr' "$work/tar.err"; then
        die "$cache_home does not support extended attributes, so view settings would be lost. Run with XDG_CACHE_HOME set to a folder on a normal Linux filesystem (ext4, btrfs, xfs)."
    fi
    local stage="$work/dolphin-settings"
    local manifest="$stage/manifest.txt"
    [[ -f $manifest ]] || die "not a dolphin-export.sh archive (no manifest): $archive"
    local format; format=$(manifest_get "$manifest" format)
    [[ $format == "$FORMAT" ]] || die "unsupported archive format '$format' (this script reads format $FORMAT)"
    if [[ -n $(find "$stage" -type l -print -quit) ]]; then
        die "the archive contains symbolic links; refusing to import it"
    fi

    local old_home archive_version installed_version=""
    old_home=$(manifest_get "$manifest" home)
    [[ $old_home == / ]] || old_home=${old_home%/}
    local new_home=$HOME
    [[ $new_home == / ]] || new_home=${new_home%/}
    archive_version=$(manifest_get "$manifest" dolphin_version)
    if command -v dolphin >/dev/null; then
        installed_version=$(QT_QPA_PLATFORM=offscreen timeout 20 dolphin --version 2>/dev/null | awk '$1 == "dolphin" { print $2; exit }' || true)
    fi

    info "Archive:   $archive"
    info "From:      $(manifest_get "$manifest" host), $(manifest_get "$manifest" exported_at), Dolphin ${archive_version:-unknown}"
    info "Installed: Dolphin ${installed_version:-unknown (not installed?)}"

    if [[ -n $archive_version && -n $installed_version ]]; then
        if version_lt "$installed_version" "$archive_version"; then
            ((force)) || die "the archive comes from a newer Dolphin ($archive_version) than the installed one ($installed_version). Update Dolphin first, or use --force (newer options are then ignored)."
            warn "importing settings from a newer Dolphin ($archive_version) into $installed_version (--force)."
        fi
    elif [[ -z $installed_version ]]; then
        warn "could not detect the installed Dolphin version; skipping the version check."
    else
        warn "the archive does not record its Dolphin version; skipping the version check."
    fi

    # Collect the whitelisted regular files from the archive (no symlinks).
    local -a plan_src=() plan_dst=()
    add_plan() { # $1 stage-relative path, $2 destination
        [[ -f $stage/$1 && ! -L $stage/$1 ]] || return 0
        plan_src+=("$stage/$1"); plan_dst+=("$2")
    }
    local rel f
    for rel in "${CONFIG_FILES[@]}"; do add_plan "config/$rel" "$config_home/$rel"; done
    for rel in "${STATE_FILES[@]}"; do add_plan "state/$rel" "$state_home/$rel"; done
    for rel in "${DATA_FILES[@]}"; do
        if ((keep_places)) && [[ $rel == user-places.xbel ]]; then continue; fi
        add_plan "data/$rel" "$data_home/$rel"
    done
    for rel in "${DATA_DIRS[@]}"; do
        [[ -d $stage/data/$rel && ! -L $stage/data/$rel ]] || continue
        while IFS= read -r -d '' f; do
            add_plan "${f#"$stage"/}" "$data_home/${f#"$stage/data/"}"
        done < <(find "$stage/data/$rel" -type f -print0 | sort -z)
    done
    # Dolphin's kconf_update upgrade steps: if the archive brings Dolphin's
    # config, record exactly the steps that config has been through, so the
    # missing ones (and only those) run - the same as an in-place upgrade.
    local sync_updates=0
    [[ -f $stage/config/dolphinrc || -d $stage/data/kxmlgui5/dolphin ]] && sync_updates=1
    local has_view_props=0
    [[ -d $stage/data/$VIEW_PROPS_DIR && ! -L $stage/data/$VIEW_PROPS_DIR ]] && has_view_props=1

    # Adapt absolute paths to this machine: the standard folders (Desktop,
    # Documents, ... - which may live on another disk) and the home folder.
    # Like Qt/KDE, a standard folder not listed in user-dirs.dirs is
    # ~/<English name>; later lines win over earlier ones.
    local -a pairs=()
    local name src_dir dst_dir
    declare -A src_dirs=() dst_dirs=()
    for name in DESKTOP:Desktop DOCUMENTS:Documents DOWNLOAD:Downloads MUSIC:Music \
                PICTURES:Pictures VIDEOS:Videos TEMPLATES:Templates PUBLICSHARE:Public; do
        src_dirs[${name%%:*}]="$old_home/${name#*:}"
        dst_dirs[${name%%:*}]="$new_home/${name#*:}"
    done
    while IFS='=' read -r name src_dir; do
        src_dirs[${name#userdir_}]=$src_dir
    done < <(grep '^userdir_[A-Z0-9_]*=' "$manifest" | tr -d '\r')
    while IFS=$'\t' read -r name dst_dir; do
        dst_dirs[$name]=$dst_dir
    done < <(read_user_dirs "$config_home/user-dirs.dirs" "$new_home")
    for name in "${!src_dirs[@]}"; do
        src_dir=${src_dirs[$name]} dst_dir=${dst_dirs[$name]:-}
        # Skip folders this machine doesn't have, unchanged ones, and source
        # folders that are the home itself (the home mapping covers those).
        [[ -n $old_home && -n $dst_dir && $src_dir == /?* && $src_dir != *[[:cntrl:]]* ]] || continue
        [[ $src_dir != "$dst_dir" && $src_dir != "$old_home" ]] || continue
        pairs+=("$src_dir" "$dst_dir")
    done
    if [[ -n $old_home && $old_home != "$new_home" && $old_home == /?* ]]; then
        pairs+=("$old_home" "$new_home")
    fi
    if ((${#pairs[@]})); then
        # Most specific first, so /home/ann/Documents wins over /home/ann.
        local -a sorted=()
        local k
        while IFS=$'\t' read -r _ k; do sorted+=("${pairs[k]}" "${pairs[k + 1]}"); done < <(
            for ((k = 0; k < ${#pairs[@]}; k += 2)); do
                printf '%d\t%d\n' "${#pairs[k]}" "$k"
            done | sort -t $'\t' -k1,1nr -k2,2n)
        info "Paths:"
        for ((k = 0; k < ${#sorted[@]}; k += 2)); do
            info "  ${sorted[k]} -> ${sorted[k + 1]}"
        done
        local i
        for i in "${!plan_src[@]}"; do
            grep -Iq . "${plan_src[$i]}" || continue   # text files only
            if grep -q $'\002' "${plan_src[$i]}"; then
                warn "${plan_src[$i]##*/} contains control characters; its paths are left as they are"
                continue
            fi
            rewrite_paths "${plan_src[$i]}" "${sorted[@]}"
        done
    fi

    info ""
    info "Files to restore:"
    local i
    for i in "${!plan_src[@]}"; do
        check_dest "${plan_dst[$i]}"
        if [[ -e ${plan_dst[$i]} ]]; then
            if cmp -s "${plan_src[$i]}" "${plan_dst[$i]}"; then info "  = ${plan_dst[$i]} (unchanged)"
            else info "  ~ ${plan_dst[$i]}"; fi
        else
            info "  + ${plan_dst[$i]}"
        fi
    done
    ((has_view_props)) && info "  ~ $data_home/$VIEW_PROPS_DIR/ (view properties, merged)"

    info ""
    info "Shared KDE settings (only these keys are touched):"
    local entry file group key target
    for entry in "${SHARED_KEYS[@]}"; do
        IFS='|' read -r file group key <<<"$entry"
        target="$config_home/$file"
        if ini_has "$stage/shared/$file" "$group" "$key"; then
            info "  set    $file [$group] $key=$(kreadconfig6 --file "$stage/shared/$file" --group "$group" --key "$key")"
        elif ini_has "$target" "$group" "$key"; then
            info "  reset  $file [$group] $key (not set in the archive)"
        fi
        if [[ -e $target || -L $target ]] || ini_has "$stage/shared/$file" "$group" "$key"; then
            check_dest "$target"
        fi
    done
    if ((sync_updates)); then
        check_dest "$config_home/kconf_updaterc"
        info ""
        info "Dolphin's settings upgrade steps the archive has not been through will run (kconf_update)."
    fi

    if ((dry_run)); then
        info ""
        info "Dry run: nothing was written."
        return 0
    fi

    # Back up the current settings in the same format, so the import can be undone.
    local backup_dir="$HOME/dolphin-settings-backups"
    mkdir -p "$backup_dir"
    local backup; backup="$backup_dir/before-import-$(date +%Y%m%d-%H%M%S)-$$.tar.gz"
    info ""
    info "Backing up current settings..."
    "$SCRIPT_DIR/dolphin-export.sh" "$backup" >/dev/null 2>"$work/backup.err" \
        || die "backup failed; nothing was imported: $(cat "$work/backup.err")"
    info "  $backup"

    dolphin_running_check   # again: something may have started Dolphin meanwhile
    info ""
    info "Importing..."
    for i in "${!plan_src[@]}"; do
        mkdir -p "$(dirname "${plan_dst[$i]}")"
        # Plain cp: writes through symlinks (dotfile managers), keeps the
        # existing file's permissions and SELinux label, copies no xattrs.
        cp -- "${plan_src[$i]}" "${plan_dst[$i]}"
    done
    # Keep executables executable (helper scripts), and user-installed service
    # menus must be executable to be loaded by KIO.
    for i in "${!plan_dst[@]}"; do
        if [[ -x ${plan_src[$i]} || ${plan_dst[$i]} == "$data_home/kio/servicemenus/"*.desktop ]]; then
            chmod u+x -- "${plan_dst[$i]}"
        fi
    done

    if ((has_view_props)); then
        mkdir -p "$data_home/$(dirname "$VIEW_PROPS_DIR")"
        tar -C "$stage/data/$(dirname "$VIEW_PROPS_DIR")" "${XATTR_OPTS[@]}" -cf - "$(basename "$VIEW_PROPS_DIR")" \
            | tar -C "$data_home/$(dirname "$VIEW_PROPS_DIR")" "${XATTR_OPTS[@]}" -xf - 2>"$work/tar.err" \
            || die "could not restore view settings: $(cat "$work/tar.err")"
        if grep -q 'xattr' "$work/tar.err"; then
            warn "$data_home does not support extended attributes; Dolphin's view settings (view mode, sorting, hidden files) could not be restored."
        fi
    fi

    for entry in "${SHARED_KEYS[@]}"; do
        IFS='|' read -r file group key <<<"$entry"
        target="$config_home/$file"
        if ini_has "$stage/shared/$file" "$group" "$key"; then
            local value
            value=$(kreadconfig6 --file "$stage/shared/$file" --group "$group" --key "$key") \
                || die "could not read $key from the archive"
            kwriteconfig6 --file "$target" --group "$group" --key "$key" -- "$value" \
                || die "could not write $file [$group] $key (the other files were already imported)"
        elif ini_has "$target" "$group" "$key"; then
            kwriteconfig6 --file "$target" --group "$group" --key "$key" --delete \
                || die "could not reset $file [$group] $key (the other files were already imported)"
        fi
    done

    if ((sync_updates)); then
        # Replace the target's Dolphin markers in kconf_updaterc with the
        # archive's "done" lists (without ctime/mtime, so the steps are checked
        # again). Other applications' markers are kept.
        local updaterc="$config_home/kconf_updaterc"
        {
            if [[ -f $updaterc ]]; then
                awk '
                    { sub(/\r$/, "") }
                    /^[ \t]*\[/ { skip = ($0 ~ /^[ \t]*\[dolphin_[^]]*\.upd\][ \t]*$/) }
                    !skip
                ' "$updaterc"
            fi
            if [[ -f $stage/shared/kconf_updaterc ]]; then
                echo
                tr -d '\r' < "$stage/shared/kconf_updaterc"
            fi
        } > "$work/kconf_updaterc"
        mkdir -p "$config_home"
        cat -- "$work/kconf_updaterc" > "$updaterc"
        local kcu
        if kcu=$(find_kconf_update); then
            local -a upd=() dirs=()
            local d
            IFS=: read -r -a dirs <<<"$data_home:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
            for d in "${dirs[@]}"; do
                for f in "$d"/kconf_update/dolphin_*.upd; do
                    if [[ -f $f ]]; then upd+=("$f"); fi
                done
            done
            if ((${#upd[@]})); then
                "$kcu" "${upd[@]}" >"$work/kconf_update.log" 2>&1 \
                    || warn "kconf_update reported a problem: $(tail -n 5 "$work/kconf_update.log")"
            else
                info "  (no Dolphin upgrade steps installed here; they will run when Dolphin is installed and you log in)"
            fi
        else
            info "  (settings upgrade steps will run at your next login)"
        fi
    fi

    info "Done. Start Dolphin to use the imported settings."
    info "To undo: $(basename "$0") $backup"
}

work=""
main "$@"
