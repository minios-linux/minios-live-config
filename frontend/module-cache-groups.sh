#!/bin/bash
# Inspect one mounted layer, not the merged root. Output is a list of cache
# groups to refresh after attach/detach. An empty list means no cache writers.
[[ $# == 1 && -d $1 ]] || exit 1
cd -- "$1" || exit 1
shopt -s nullglob
set -o pipefail

has_path() {
    local ENTRY
    for ENTRY; do
        [[ ! -e $ENTRY && ! -L $ENTRY ]] || return 0
    done
    return 1
}

# ld.so.conf and Fontconfig can include directories outside /usr. Walk the
# layer once without following symlinks. Whiteouts may hide entire subtrees.
FILES=$(find . \
    \( -name '.wh.*' -o -type c \) -printf 'all\n' -quit -o \
    \( -name 'lib*.so*' -o -name 'ld-*.so*' \) -printf 'ldconfig\n' -o \
    \( -iname '*.ttf' -o -iname '*.otf' -o -iname '*.ttc' -o -iname '*.pcf*' \
       -o -iname '*.pfa' -o -iname '*.pfb' -o -iname '*.bdf*' \) -printf 'fonts\n' |
    sort -u) || exit 1
if [[ $'\n'$FILES$'\n' == *$'\nall\n'* ]] || has_path usr/sbin/minios-update-cache usr/lib/live/module-cache-groups.sh; then
    echo all
    exit 0
fi

if [[ $FILES == *ldconfig* ]] || has_path etc/ld.so.{conf,conf.d,cache}; then
    echo ldconfig
fi
has_path {usr,usr/local}/share/mime && echo mime
has_path {usr,usr/local}/share/applications && echo desktop
has_path {usr,usr/local}/share/glib-2.0/schemas && echo schemas
# A bundle can add icons to a theme whose index.theme lives in a lower layer.
for DIR in usr/share/icons usr/local/share/icons; do
    if [[ -L $DIR ]]; then echo icons; break; fi
    for THEME in "$DIR"/*; do
        # A newline cannot be represented in the line-based selection.
        if [[ $THEME == *$'\n'* ]]; then echo icons; break 2; fi
        # Removing even a non-directory entry can reveal a theme below it.
        printf '%s\n' "$THEME"
    done
done
if [[ $FILES == *fonts* ]] || has_path {usr,usr/local}/share/{fonts,ghostscript/fonts,texmf/fonts} \
    etc/fonts usr/share/fontconfig var/cache/fontconfig; then
    echo fonts
fi
has_path usr/lib/gdk-pixbuf-2.0 usr/lib/*-linux-gnu/gdk-pixbuf-2.0 && echo pixbuf
has_path usr/lib/*-linux-gnu/{gio/modules,gtk-4.0/4.0.0/{immodules,printbackends}} && echo gio
has_path usr/lib/gtk-2.0 usr/lib/*-linux-gnu/{gtk-2.0,gtk-3.0} && echo gtk
has_path {etc,run,usr/local/lib,usr/lib,lib}/udev/{hwdb.d,hwdb.bin} && echo hwdb
has_path {usr/lib,lib}/modules/"$(uname -r)" etc/modprobe.d && echo kernel
exit 0
