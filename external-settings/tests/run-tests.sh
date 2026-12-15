#!/bin/bash
# Self-test for dolphin-export.sh / dolphin-import.sh. Only touches fake home
# folders under ~/.cache/dolphin-settings-tests; your real settings are never read or written.
set -u
TOOLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=${XDG_CACHE_HOME:-$HOME/.cache}/dolphin-settings-tests
rm -rf "$T"; mkdir -p "$T"
unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass+1)); }
bad() { echo "FAIL: $*"; fail=$((fail+1)); }
check() { local desc=$1; shift; if "$@"; then ok "$desc"; else bad "$desc"; fi; }

SRC="$T/src home/alice"
DST="$T/dst home/bob"
mkdir -p "$SRC/.config" "$SRC/.local/state" "$SRC/.local/share/kxmlgui5/dolphin" \
         "$SRC/.local/share/kio/servicemenus/helpers" "$SRC/.local/share/kfile" \
         "$SRC/.local/share/dolphin/view_properties/global" "$SRC/.local/share/dolphin/view_properties/local/abc="

cat > "$SRC/.config/dolphinrc" <<EOF
[General]
Version=202
HomeUrl=$SRC/Work
ViewPropsTimestamp=2026,1,1,0,0,0
GlobalViewProps=false

[PreviewSettings]
Plugins=imagethumbnail,jpegthumbnail

[VersionControl]
enabledPlugins=Git

[MainWindow]
MenuBar=Enabled
EOF
cat > "$SRC/.config/kdeglobals" <<'EOF'
[General]
ColorScheme=SourceScheme

[KDE]
ShowDeleteCommand=true
SingleClick=true

[PreviewSettings]
MaximumSize=10485760
Plugins=videothumbnail,textthumbnail
MaximumRemoteSize=0
EnableRemoteFolderThumbnail=true
EOF
cat > "$SRC/.config/kiorc" <<'EOF'
[Confirmations]
ConfirmDelete=false
ConfirmTrash=true

[Executable scripts]
behaviourOnLaunch=execute

[UnrelatedSource]
foo=bar
EOF
printf '[Show]\nopenwithfoo=false\n' > "$SRC/.config/kservicemenurc"
printf '[%s/.local/share/Trash]\nDays=7\nUseTimeLimit=true\n' "$SRC" > "$SRC/.config/ktrashrc"
printf '<!DOCTYPE gui SYSTEM "kpartgui.dtd">\n<gui name="dolphin" version="50"><ActionProperties><Action name="new_tab" shortcut="Ctrl+Y"/></ActionProperties></gui>\n' > "$SRC/.local/share/kxmlgui5/dolphin/dolphinui.rc"
printf '[Desktop Entry]\nType=Service\nActions=a\n[Desktop Action a]\nExec=%s/bin/do-thing %%F\n' "$SRC" > "$SRC/.local/share/kio/servicemenus/mine.desktop"
chmod 644 "$SRC/.local/share/kio/servicemenus/mine.desktop"
printf '#!/bin/sh\necho hi\n' > "$SRC/.local/share/kio/servicemenus/helpers/run.sh"; chmod 755 "$SRC/.local/share/kio/servicemenus/helpers/run.sh"
printf '<xbel><bookmark href="file://%s/Proj"/></xbel>\n' "$SRC" > "$SRC/.local/share/kfile/bookmarks.xml"
cat > "$SRC/.local/share/user-places.xbel" <<EOF
<xbel>
 <bookmark href="file://$SRC/Work"/>
 <bookmark href="file://${SRC}2/lookalike"/>
 <bookmark href="file:///mnt$SRC/notmine"/>
 <bookmark href="file://$SRC"/>
</xbel>
EOF
printf '[FilterBar]\ncaseSensitive=true\n' > "$SRC/.local/state/dolphinstaterc"
setfattr -n 'user.kde.fm.viewproperties#1' -v '[Dolphin]
ViewMode=2
Version=4' "$SRC/.local/share/dolphin/view_properties/global"
printf '[Dolphin]\nViewMode=3\nVersion=4\n' > "$SRC/.local/share/dolphin/view_properties/local/abc=/.directory"

# Destination: pre-existing unrelated settings that must survive.
mkdir -p "$DST/.config" "$DST/.local/share" "$DST/dotfiles"
cat > "$DST/.config/kdeglobals" <<'EOF'
[General]
ColorScheme=DestScheme

[KDE]
SingleClick=false
EOF
printf '[UnrelatedDest]\nkeep=yes\n\n[Confirmations]\nConfirmEmptyTrash=false\n' > "$DST/.config/kiorc"
printf '[General]\nVersion=202\n' > "$DST/dotfiles/dolphinrc"
ln -s ../dotfiles/dolphinrc "$DST/.config/dolphinrc"

echo "### A. export rich source (path with spaces)"
( cd "$T" && HOME="$SRC" "$TOOLS/dolphin-export.sh" "$T/rich.tar.gz" ) ; check "export exit 0" test $? -eq 0
check "archive has shared/kiorc" bash -c "tar -tzf '$T/rich.tar.gz' | grep -q shared/kiorc"
check "unrelated kiorc group not exported" bash -c "! tar -xOzf '$T/rich.tar.gz' dolphin-settings/shared/kiorc | grep -q Unrelated"
check "SingleClick not exported" bash -c "! tar -xOzf '$T/rich.tar.gz' dolphin-settings/shared/kdeglobals | grep -q SingleClick"

echo "### A2. import into different home"
HOME="$DST" "$TOOLS/dolphin-import.sh" "$T/rich.tar.gz" > "$T/importA.log" 2>&1; rc=$?
check "import exit 0" test $rc -eq 0 || cat "$T/importA.log"
D="$DST/.config"
check "HomeUrl rewritten" grep -qx "HomeUrl=$DST/Work" "$D/dolphinrc"
check "dolphinrc symlink preserved" test -L "$D/dolphinrc"
check "write-through to dotfiles" grep -q "enabledPlugins=Git" "$DST/dotfiles/dolphinrc"
check "kdeglobals dest scheme kept" grep -qx "ColorScheme=DestScheme" "$D/kdeglobals"
check "kdeglobals SingleClick dest kept" grep -qx "SingleClick=false" "$D/kdeglobals"
check "ShowDeleteCommand imported" grep -qx "ShowDeleteCommand=true" "$D/kdeglobals"
check "kdeglobals preview Plugins imported" grep -qx "Plugins=videothumbnail,textthumbnail" "$D/kdeglobals"
check "MaximumSize imported" grep -qx "MaximumSize=10485760" "$D/kdeglobals"
check "MaximumRemoteSize=0 imported" grep -qx "MaximumRemoteSize=0" "$D/kdeglobals"
check "kiorc unrelated dest kept" grep -qx "keep=yes" "$D/kiorc"
check "kiorc unrelated source not imported" bash -c "! grep -q UnrelatedSource '$D/kiorc'"
check "ConfirmDelete imported" grep -qx "ConfirmDelete=false" "$D/kiorc"
check "ConfirmEmptyTrash reset (absent in source)" bash -c "! grep -q ConfirmEmptyTrash '$D/kiorc'"
check "behaviourOnLaunch imported" grep -qx "behaviourOnLaunch=execute" "$D/kiorc"
check "ktrashrc group path rewritten" grep -qF "[$DST/.local/share/Trash]" "$D/ktrashrc"
check "kservicemenurc imported" grep -qx "openwithfoo=false" "$D/kservicemenurc"
check "xmlgui rc imported" grep -q 'Ctrl+Y' "$DST/.local/share/kxmlgui5/dolphin/dolphinui.rc"
check "servicemenu Exec rewritten" grep -qF "Exec=$DST/bin/do-thing" "$DST/.local/share/kio/servicemenus/mine.desktop"
check "servicemenu made executable" test -x "$DST/.local/share/kio/servicemenus/mine.desktop"
check "helper script executable" test -x "$DST/.local/share/kio/servicemenus/helpers/run.sh"
DST_ENC=${DST// /%20}
check "bookmarks rewritten (URL-encoded)" grep -qF "file://$DST_ENC/Proj" "$DST/.local/share/kfile/bookmarks.xml"
P="$DST/.local/share/user-places.xbel"
check "places rewritten (URL-encoded)" grep -qF "file://$DST_ENC/Work" "$P"
check "places home itself rewritten" grep -qF "href=\"file://$DST_ENC\"" "$P"
check "lookalike home not rewritten" grep -qF "file://${SRC}2/lookalike" "$P"
check "/mnt prefix not rewritten" grep -qF "file:///mnt$SRC/notmine" "$P"
check "staterc imported" grep -qx "caseSensitive=true" "$DST/.local/state/dolphinstaterc"
check "global xattr imported" bash -c "getfattr --only-values -n 'user.kde.fm.viewproperties#1' '$DST/.local/share/dolphin/view_properties/global' 2>/dev/null | grep -q ViewMode=2"
check "local .directory imported" grep -q ViewMode=3 "$DST/.local/share/dolphin/view_properties/local/abc=/.directory"
check "only user.* xattrs in archive" bash -c "! zcat '$T/rich.tar.gz' | grep -a -o 'SCHILY.xattr[^=]*' | grep -qv 'SCHILY.xattr.user'"
check "no temp dirs left" bash -c "! ls '$DST/.cache' 2>/dev/null | grep -q dolphin-"

echo "### B. second import is idempotent"
cp -a "$DST" "$T/dst-after-A"
HOME="$DST" "$TOOLS/dolphin-import.sh" "$T/rich.tar.gz" > "$T/importB.log" 2>&1
check "re-import exit 0" test $? -eq 0
check "re-import changes nothing (except backups)" diff -r --exclude=dolphin-settings-backups "$T/dst-after-A" "$DST"

echo "### C. undo with the first backup"
first_backup=$(ls "$DST/dolphin-settings-backups/" | sort | head -1)
HOME="$DST" "$TOOLS/dolphin-import.sh" "$DST/dolphin-settings-backups/$first_backup" > "$T/importC.log" 2>&1
check "undo exit 0" test $? -eq 0
check "undo restored dotfile dolphinrc" bash -c "grep -qx 'Version=202' '$DST/dotfiles/dolphinrc' && ! grep -q enabledPlugins '$DST/dotfiles/dolphinrc'"
check "undo restored kiorc ConfirmEmptyTrash" grep -qx "ConfirmEmptyTrash=false" "$D/kiorc"
check "undo removed ConfirmDelete" bash -c "! grep -q ConfirmDelete '$D/kiorc'"
check "undo removed ShowDeleteCommand" bash -c "! grep -q ShowDeleteCommand '$D/kdeglobals'"
check "undo kept dest scheme" grep -qx "ColorScheme=DestScheme" "$D/kdeglobals"

echo "### D. version guards"
mk_variant() { # $1 out, $2 sed expr on manifest
    rm -rf "$T/v"; mkdir "$T/v"; tar -C "$T/v" --xattrs --xattrs-include='user.*' -xzf "$T/rich.tar.gz"
    sed -i "$2" "$T/v/dolphin-settings/manifest.txt"
    tar -C "$T/v" --xattrs --xattrs-include='user.*' -czf "$1" dolphin-settings
}
mk_variant "$T/newer.tar.gz" 's/^dolphin_version=.*/dolphin_version=99.1.0/'
HOME="$DST" "$TOOLS/dolphin-import.sh" "$T/newer.tar.gz" > "$T/importD.log" 2>&1
check "newer archive refused" test $? -ne 0
HOME="$DST" "$TOOLS/dolphin-import.sh" --force "$T/newer.tar.gz" > "$T/importD2.log" 2>&1
check "newer archive accepted with --force" test $? -eq 0
mk_variant "$T/badfmt.tar.gz" 's/^format=.*/format=7/'
HOME="$DST" "$TOOLS/dolphin-import.sh" "$T/badfmt.tar.gz" > /dev/null 2>&1
check "unknown format refused" test $? -ne 0
echo junk > "$T/junk.tar.gz"
HOME="$DST" "$TOOLS/dolphin-import.sh" "$T/junk.tar.gz" > /dev/null 2>&1
check "junk archive refused" test $? -ne 0

echo "### E. older archive re-runs Dolphin's kconf_update steps"
OLD="$T/old home/carol"; mkdir -p "$OLD/.config"
cat > "$OLD/.config/kconf_updaterc" <<'EOF'
[dolphin_statusandlocationbarssettings.upd]
ctime=1
done=25.04-convert-bool-showstatusbar-to-enum-showstatusbar
mtime=1

[other_app.upd]
done=keepme
EOF
mk_variant "$T/older.tar.gz" 's/^dolphin_version=.*/dolphin_version=24.12.0/'
rm -rf "$T/v2"; mkdir "$T/v2"; tar -C "$T/v2" --xattrs --xattrs-include='user.*' -xzf "$T/older.tar.gz"
printf '[General]\nVersion=202\nShowStatusBar=true\n\n[DetailsMode]\nLeadingPadding=12\n' > "$T/v2/dolphin-settings/config/dolphinrc"
tar -C "$T/v2" --xattrs --xattrs-include='user.*' -czf "$T/older.tar.gz" dolphin-settings
HOME="$OLD" "$TOOLS/dolphin-import.sh" "$T/older.tar.gz" > "$T/importE.log" 2>&1
check "older import exit 0" test $? -eq 0 || cat "$T/importE.log"
check "ShowStatusBar converted to Small" grep -qx "ShowStatusBar=Small" "$OLD/.config/dolphinrc"
# (dolphin_detailsmodesettings.upd uses File=/Key= renames, which KF6 kconf_update no longer performs; native upgrades behave the same)
check "other app's kconf_update marker kept" grep -qx "done=keepme" "$OLD/.config/kconf_updaterc"

echo "### F. empty home export/import"
EMP="$T/empty/dave"; mkdir -p "$EMP"
( cd "$T" && HOME="$EMP" "$TOOLS/dolphin-export.sh" "$T/empty.tar.gz" ) > /dev/null 2>&1
check "empty export works" test -f "$T/empty.tar.gz"
HOME="$EMP" "$TOOLS/dolphin-import.sh" "$T/empty.tar.gz" > /dev/null 2>&1
check "empty import works" test $? -eq 0


echo "### H. review regressions"
# CRLF config files on the source side
CR="$T/crlf/erin"; mkdir -p "$CR/.config"
printf '[KDE]\r\nShowDeleteCommand=true\r\n\r\n[PreviewSettings]\r\nMaximumSize=111\r\n' > "$CR/.config/kdeglobals"
printf '[General]\r\nVersion=202\r\n' > "$CR/.config/dolphinrc"
( cd "$T" && HOME="$CR" "$TOOLS/dolphin-export.sh" "$T/crlf.tar.gz" ) > /dev/null 2>&1
check "CRLF kdeglobals keys exported" bash -c "tar -xOzf '$T/crlf.tar.gz' dolphin-settings/shared/kdeglobals | grep -q 'MaximumSize=111'"
check "CRLF dolphinrc version in manifest" bash -c "tar -xOzf '$T/crlf.tar.gz' dolphin-settings/manifest.txt | grep -qx 'config_version=202'"
# Apostrophe in the home path (cleanup trap quoting)
AP="$T/ap/o'brien"; mkdir -p "$AP/.config"; printf '[General]\nVersion=202\n' > "$AP/.config/dolphinrc"
( cd "$T" && HOME="$AP" "$TOOLS/dolphin-export.sh" "$T/ap.tar.gz" ) > /dev/null 2>&1
check "export with apostrophe home exits 0" test $? -eq 0
check "no export temp left (apostrophe)" test -z "$(ls "$AP/.cache" | grep dolphin-export)"
HOME="$AP" "$TOOLS/dolphin-import.sh" "$T/ap.tar.gz" > /dev/null 2>&1
check "import with apostrophe home exits 0" test $? -eq 0
# Percent-encoded home in places
PS="$T/pct/src user"; PD="$T/pct/dst user2"; mkdir -p "$PS/.local/share" "$PD"
enc_src=$(printf '%s' "$PS" | sed 's/ /%20/g'); enc_dst=$(printf '%s' "$PD" | sed 's/ /%20/g')
printf '<xbel><bookmark href="file://%s/Docs"/></xbel>\n' "$enc_src" > "$PS/.local/share/user-places.xbel"
( cd "$T" && HOME="$PS" "$TOOLS/dolphin-export.sh" "$T/pct.tar.gz" ) > /dev/null 2>&1
HOME="$PD" "$TOOLS/dolphin-import.sh" "$T/pct.tar.gz" > /dev/null 2>&1
check "percent-encoded home rewritten" grep -qF "file://$enc_dst/Docs" "$PD/.local/share/user-places.xbel"
# Destination is a directory -> refuse before writing
DD="$T/dirdest/frank"; mkdir -p "$DD/.config/dolphinrc"
HOME="$DD" "$TOOLS/dolphin-import.sh" "$T/rich.tar.gz" > /dev/null 2>&1
check "directory destination refused" test $? -ne 0
check "nothing written into directory destination" bash -c "[ -z \"\$(ls -A '$DD/.config/dolphinrc')\" ] && [ ! -d '$DD/dolphin-settings-backups' ]"
# Symlink inside the archive -> refuse
rm -rf "$T/sl"; mkdir -p "$T/sl"; tar -C "$T/sl" -xzf "$T/rich.tar.gz"
ln -s /etc/passwd "$T/sl/dolphin-settings/data/user-places.xbel.link"
tar -C "$T/sl" -czf "$T/symlink.tar.gz" dolphin-settings
HOME="$DST" "$TOOLS/dolphin-import.sh" "$T/symlink.tar.gz" > /dev/null 2>&1
check "archive with symlink refused" test $? -ne 0
# Locale-only key in a shared file must not be treated as the plain key
LC="$T/loc/gina"; mkdir -p "$LC/.config"; printf '[PreviewSettings]\nMaximumSize[de]=5\n' > "$LC/.config/kdeglobals"
( cd "$T" && HOME="$LC" "$TOOLS/dolphin-export.sh" "$T/loc.tar.gz" ) > /dev/null 2>&1
check "locale-only key not exported" bash -c "! tar -tzf '$T/loc.tar.gz' | grep -q shared/kdeglobals"

echo "### I. kconf_update markers travel with the config"
KS="$T/kcu/src/henry"; KD="$T/kcu/dst/ivy"
mkdir -p "$KS/.config" "$KS/.local/share/kxmlgui5/dolphin" "$KD/.config"
printf '[General]\nVersion=202\nUseTabForSwitchingSplitView=true\n' > "$KS/.config/dolphinrc"
printf '<!DOCTYPE gui>\n<gui name="dolphin" version="50"><ActionProperties><Action name="new_tab" shortcut="Ctrl+Y"/></ActionProperties></gui>\n' > "$KS/.local/share/kxmlgui5/dolphin/dolphinui.rc"
cat > "$KS/.config/kconf_updaterc" <<'EOF'
[dolphin_tab_key_shortcut_for_focus_other_view.upd]
ctime=1
done=tab_key_shortcut_for_focus_other_view
mtime=1

[dolphin_statusandlocationbarssettings.upd]
done=25.04-convert-bool-showstatusbar-to-enum-showstatusbar
EOF
( cd "$T" && HOME="$KS" "$TOOLS/dolphin-export.sh" "$T/kcu.tar.gz" ) > /dev/null 2>&1
check "markers exported without ctime/mtime" bash -c "tar -xOzf '$T/kcu.tar.gz' dolphin-settings/shared/kconf_updaterc | grep -q '^done=tab_key' && ! tar -xOzf '$T/kcu.tar.gz' dolphin-settings/shared/kconf_updaterc | grep -q time="
printf '[dolphin_tab_key_shortcut_for_focus_other_view.upd]\ndone=\n\n[other.upd]\ndone=x\n' > "$KD/.config/kconf_updaterc"
HOME="$KD" "$TOOLS/dolphin-import.sh" "$T/kcu.tar.gz" > "$T/importI.log" 2>&1
check "import with markers exit 0" test $? -eq 0
check "already-done step not re-run (no duplicate shortcut)" bash -c "! grep -q focus_inactive_split_view '$KD/.local/share/kxmlgui5/dolphin/dolphinui.rc'"
check "other app marker kept" grep -qx "done=x" "$KD/.config/kconf_updaterc"
# Same config but the archive has no markers: the step must run (like a fresh upgrade)
rm -rf "$T/v3"; mkdir "$T/v3"; tar -C "$T/v3" -xzf "$T/kcu.tar.gz"; rm "$T/v3/dolphin-settings/shared/kconf_updaterc"
tar -C "$T/v3" -czf "$T/kcu-nomarkers.tar.gz" dolphin-settings
KD2="$T/kcu/dst/jay"; mkdir -p "$KD2"
HOME="$KD2" "$TOOLS/dolphin-import.sh" "$T/kcu-nomarkers.tar.gz" > /dev/null 2>&1
check "missing step runs when not recorded" grep -q focus_inactive_split_view "$KD2/.local/share/kxmlgui5/dolphin/dolphinui.rc"

echo "### J. refuses to run as root"
if unshare -r true 2>/dev/null; then
    unshare -r env HOME="$DST" "$TOOLS/dolphin-import.sh" "$T/rich.tar.gz" > /dev/null 2>&1
    check "import refuses root" test $? -ne 0
    unshare -r env HOME="$SRC" "$TOOLS/dolphin-export.sh" "$T/root.tar.gz" > /dev/null 2>&1
    check "export refuses root" test $? -ne 0
else
    echo "SKIP: user namespaces unavailable"
fi

echo "### K. final-review regressions"
for bad in kdeglobals kiorc kconf_updaterc; do
    BH="$T/badtarget/$bad"; mkdir -p "$BH/.config/$bad"
    HOME="$BH" "$TOOLS/dolphin-import.sh" "$T/rich.tar.gz" > /dev/null 2>&1; rc=$?
    check "refuses when $bad is a directory, before writing" bash -c "test $rc -ne 0 && [ ! -e '$BH/.config/dolphinrc' ] && [ ! -d '$BH/dolphin-settings-backups' ]" 
done
PF="$T/parentfile/lee"; mkdir -p "$PF/.local/share"; touch "$PF/.local/share/kfile"
HOME="$PF" "$TOOLS/dolphin-import.sh" "$T/rich.tar.gz" > /dev/null 2>&1; rc=$?
check "refuses when a parent path is a file, before writing" bash -c "test $rc -ne 0 && [ ! -e '$PF/.config/dolphinrc' ]"
EX="$T/execmode/max"; mkdir -p "$EX/.local/share/kio/servicemenus/helpers"
printf 'old\n' > "$EX/.local/share/kio/servicemenus/helpers/run.sh"; chmod 644 "$EX/.local/share/kio/servicemenus/helpers/run.sh"
HOME="$EX" "$TOOLS/dolphin-import.sh" "$T/rich.tar.gz" > /dev/null 2>&1
check "existing helper script made executable" test -x "$EX/.local/share/kio/servicemenus/helpers/run.sh"
CRH="$T/crlfhome/src/nina"; mkdir -p "$CRH/.config"; printf '[General]\r\nVersion=202\r\nHomeUrl=%s\r\n' "$CRH" > "$CRH/.config/dolphinrc"
( cd "$T" && HOME="$CRH" "$TOOLS/dolphin-export.sh" "$T/crlfhome.tar.gz" ) > /dev/null 2>&1
CRD="$T/crlfhome/dst/oscar"; mkdir -p "$CRD"
HOME="$CRD" "$TOOLS/dolphin-import.sh" "$T/crlfhome.tar.gz" > /dev/null 2>&1
check "home at end of CRLF line rewritten" grep -q "HomeUrl=$CRD"$'\r' "$CRD/.config/dolphinrc"
IND="$T/indent/pat"; mkdir -p "$IND/.config"; printf '[General]\nVersion=202\n' > "$IND/.config/dolphinrc"
printf '[dolphin_x.upd]\n  done = a , b\n' > "$IND/.config/kconf_updaterc"
( cd "$T" && HOME="$IND" "$TOOLS/dolphin-export.sh" "$T/indent.tar.gz" ) > /dev/null 2>&1
check "indented done= markers exported normalized" bash -c "tar -xOzf '$T/indent.tar.gz' dolphin-settings/shared/kconf_updaterc | grep -qx 'done=a,b'"

echo "### L. standard folders on another disk <-> default layout"
DISK="$T/layout/mnt/data"          # stands in for a second disk, e.g. /mnt/data
DH="$T/layout/desk/user"; LH="$T/layout/lap/user"
mkdir -p "$DH/.config" "$DH/.local/share" "$DH/.local/state" "$LH/.config" "$LH/.local/share" "$DISK"
userdirs() { # $1 = base for the standard folders ("$HOME" for the default layout)
    for n in DESKTOP:Desktop DOCUMENTS:Documents DOWNLOAD:Downloads MUSIC:Music PICTURES:Pictures VIDEOS:Videos TEMPLATES:Templates PUBLICSHARE:Public; do
        printf 'XDG_%s_DIR="%s/%s"\n' "${n%%:*}" "$1" "${n#*:}"
    done
    printf 'XDG_PROJECTS_DIR="$HOME/Projects"\n'
}
userdirs "$DISK" > "$DH/.config/user-dirs.dirs"
userdirs '$HOME' > "$LH/.config/user-dirs.dirs"
cat > "$DH/.config/dolphinrc" <<EOF
[General]
Version=202

[ExtractDialog]
DirHistory[\$e]=$DISK/Downloads/,$DISK/Downloads/Ascendio/
EOF
printf '[KFileDialog Settings]\nRecent URLs[$e]=file://%s/Music/,file://%s/Projects/,file:///mnt/other-disk/x/\n' "$DISK" "$DH" > "$DH/.local/state/dolphinstaterc"
cat > "$DH/.local/share/user-places.xbel" <<EOF
<xbel>
 <bookmark href="file://$DH"/>
 <bookmark href="file://$DISK/Documents/Projects"/>
 <bookmark href="file://$DISK/Downloads"/>
 <bookmark href="file://$DISK"/>
</xbel>
EOF
printf '<xbel><bookmark href="file://%s/Projects/"/></xbel>\n' "$LH" > "$LH/.local/share/user-places.xbel"
cp "$LH/.local/share/user-places.xbel" "$T/layout/lap-places.orig"
( cd "$T" && HOME="$DH" "$TOOLS/dolphin-export.sh" "$T/desk.tar.gz" ) > /dev/null 2>&1
check "manifest records the folders' locations" bash -c "tar -xOzf '$T/desk.tar.gz' dolphin-settings/manifest.txt | grep -qx 'userdir_DOCUMENTS=$DISK/Documents'"
HOME="$LH" "$TOOLS/dolphin-import.sh" --keep-places "$T/desk.tar.gz" > "$T/importL.log" 2>&1
check "desk -> default layout import exit 0" test $? -eq 0
check "dolphinrc: disk Downloads mapped to home" grep -qF "DirHistory[\$e]=$LH/Downloads/,$LH/Downloads/Ascendio/" "$LH/.config/dolphinrc"
check "staterc: disk Music mapped, home Projects mapped, other disk untouched" grep -qF "Recent URLs[\$e]=file://$LH/Music/,file://$LH/Projects/,file:///mnt/other-disk/x/" "$LH/.local/state/dolphinstaterc"
check "--keep-places keeps this machine's Places" cmp -s "$T/layout/lap-places.orig" "$LH/.local/share/user-places.xbel"
check "no source paths left" bash -c "! grep -rqF -e '$DISK' -e '$DH' '$LH/.config/dolphinrc' '$LH/.local/state/dolphinstaterc'"
# Without --keep-places the Places panel is imported and mapped too
LH2="$T/layout/lap2/user"; mkdir -p "$LH2/.config"; userdirs '$HOME' > "$LH2/.config/user-dirs.dirs"
HOME="$LH2" "$TOOLS/dolphin-import.sh" "$T/desk.tar.gz" > /dev/null 2>&1
P2="$LH2/.local/share/user-places.xbel"
check "places: disk Documents/Projects mapped" grep -qF "file://$LH2/Documents/Projects" "$P2"
check "places: disk Downloads mapped" grep -qF "file://$LH2/Downloads\"" "$P2"
check "places: home mapped" grep -qF "href=\"file://$LH2\"" "$P2"
check "places: disk root itself left alone" grep -qF "href=\"file://$DISK\"" "$P2"
# Reverse: default layout -> second-disk layout
DH2="$T/layout/desk2/user"; mkdir -p "$DH2/.config"; userdirs "$DISK" > "$DH2/.config/user-dirs.dirs"
( cd "$T" && HOME="$LH" "$TOOLS/dolphin-export.sh" "$T/lap.tar.gz" ) > /dev/null 2>&1
HOME="$DH2" "$TOOLS/dolphin-import.sh" "$T/lap.tar.gz" > /dev/null 2>&1
check "default -> desk layout: home Downloads mapped to disk" grep -qF "DirHistory[\$e]=$DISK/Downloads/,$DISK/Downloads/Ascendio/" "$DH2/.config/dolphinrc"
check "default -> desk layout: Projects stays in home" grep -qF "file://$DH2/Projects/" "$DH2/.local/share/user-places.xbel"
# Target without user-dirs.dirs (first login pending): standard English folder names
LH3="$T/layout/lap3/user"; mkdir -p "$LH3"
HOME="$LH3" "$TOOLS/dolphin-import.sh" "$T/desk.tar.gz" > /dev/null 2>&1
check "no user-dirs.dirs: defaults used" grep -qF "DirHistory[\$e]=$LH3/Downloads/" "$LH3/.config/dolphinrc"

echo "### M. folder mapping edge cases"
EM="$T/layout2"; DK="$EM/mnt/disk"
mkdir -p "$EM/src/u/.config" "$DK"
# Source keeps Documents on a disk; Downloads written twice (last wins); a "$" in Music's name
cat > "$EM/src/u/.config/user-dirs.dirs" <<EOF
XDG_DOCUMENTS_DIR="$DK/Documents"
XDG_DOWNLOAD_DIR="$DK/OldDownloads"
XDG_DOWNLOAD_DIR="$DK/Downloads"
XDG_MUSIC_DIR="$DK/My \\\$Music"
EOF
printf '[General]\nVersion=202\nA=%s/Documents/r.pdf\nB=%s/OldDownloads/x\nC=%s/Downloads/y\nD=%s/My $Music/z\nE=%s/Pictures/p\n' "$DK" "$DK" "$DK" "$DK" "$EM/src/u" > "$EM/src/u/.config/dolphinrc"
( cd "$T" && HOME="$EM/src/u" "$TOOLS/dolphin-export.sh" "$T/edge-layout.tar.gz" ) > /dev/null 2>&1
# Target: user-dirs.dirs exists but has no DOCUMENTS line; Music "disabled" (points at home)
EMT="$EM/dst/v"; mkdir -p "$EMT/.config"
printf 'XDG_DOWNLOAD_DIR="$HOME/Downloads"\nXDG_MUSIC_DIR="$HOME/"\n' > "$EMT/.config/user-dirs.dirs"
HOME="$EMT" "$TOOLS/dolphin-import.sh" "$T/edge-layout.tar.gz" > "$T/importM.log" 2>&1
check "missing target entry defaults to ~/Documents" grep -qx "A=$EMT/Documents/r.pdf" "$EMT/.config/dolphinrc"
check "duplicate source lines: last one wins" bash -c "grep -qx 'C=$EMT/Downloads/y' '$EMT/.config/dolphinrc' && grep -qx 'B=$DK/OldDownloads/x' '$EMT/.config/dolphinrc'"
check "escaped \$ in folder name + disabled target folder maps to home" grep -qxF "D=$EMT/z" "$EMT/.config/dolphinrc"
check "source without entry: ~/Pictures default mapped" grep -qx "E=$EMT/Pictures/p" "$EMT/.config/dolphinrc"

echo "### G. refuses existing output / bad args"
HOME="$SRC" "$TOOLS/dolphin-export.sh" "$T/rich.tar.gz" > /dev/null 2>&1
check "export refuses to overwrite" test $? -ne 0
HOME="$DST" "$TOOLS/dolphin-import.sh" > /dev/null 2>&1
check "import without archive fails" test $? -ne 0

echo
echo "passed=$pass failed=$fail"
