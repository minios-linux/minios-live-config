#!/usr/bin/env bats

setup() {
    ROOT=$(CDPATH= cd -- "$BATS_TEST_DIRNAME/.." && pwd)
    WORK=$(mktemp -d "${BATS_TEST_TMPDIR:-${TMPDIR:-/tmp}}/minios-cache-test.XXXXXX")
    SYSTEM="$WORK/system"
    BIN="$WORK/bin"
    BUNDLES="$WORK/mounted bundles"
    SHARE="$SYSTEM/usr/share"
    LOG="$SYSTEM/var/log/minios"
    mkdir -p "$BIN" "$BUNDLES" "$SYSTEM/usr/lib/live" "$SYSTEM/root" "$SYSTEM/run" "$WORK/calls"
    : >"$WORK/cmdline"
    cp "$ROOT/frontend/config.sh" "$SYSTEM/usr/lib/live/"

    # Relocate the real helper's installed paths in a private copy and fail
    # setup if its root assignment ever changes.
    helper="$ROOT/frontend/minios-update-cache"
    grep -Fxq 'ROOT=' "$helper"
    sed -e 's@^ROOT=$@ROOT=$TEST_WORK/system@' \
        -e 's@^\. /usr/lib/live/config\.sh$@. "$ROOT/usr/lib/live/config.sh"@' \
        -e 's@HOME=/root@HOME="$ROOT/root"@' \
        "$helper" >"$WORK/frontend"

    # Allowlist the helper's PATH so optional tools cannot fall back to the
    # host's commands. Tests opt in to individual real generators below.
    link_tools cat chmod cmp date find flock mkdir mktemp mv rm
    mock_tool id 'printf "0\n"'
    mock_tool ldconfig ': >"$TEST_WORK/calls/ldconfig"'
    kernel=6.12.0-fixture
    mock_tool uname "printf '%s\n' '$kernel'"
}

teardown() {
    rm -rf -- "$WORK"
}

link_tools() {
    local name path
    for name; do
        path=$(command -v "$name") || continue
        ln -s "$path" "$BIN/$name"
    done
}

require_tools() {
    local name
    for name; do
        command -v "$name" >/dev/null || skip "$name is not installed"
    done
}

link_cache_writers() {
    local name path
    require_tools "$@"
    for name; do
        path=$(command -v "$name")
        # These writers accept the destination as their last argument.
        # Guard it even when the suite runs under root.
        mock_tool "$name" '
            if (($# == 0)) || [[ "${!#}" != "$TEST_WORK/system/"* ]]; then
                printf "%s\n" "cache writer was given an unisolated destination" >&2
                exit 98
            fi
            exec '"$(printf '%q' "$path")"' "$@"
        '
    done
}

mock_tool() {
    [ ! -L "$BIN/$1" ] || return 1
    printf '#!/bin/bash\n%s\n' "$2" >"$BIN/$1"
    chmod +x "$BIN/$1"
}

refresh() {
    local result=0
    # A regular output file means a forgotten background job cannot make
    # Bats wait for its inherited stdout/stderr pipe to be closed.
    env -i PATH="$BIN" TEST_WORK="$WORK" MINIOS_CACHE_GROUPS="${MINIOS_CACHE_GROUPS-all}" \
        MINIOS_DRIVER_BUNDLE="${MINIOS_DRIVER_BUNDLE-all}" \
        XDG_DATA_HOME="$SYSTEM/root" XDG_DATA_DIRS="$SYSTEM/usr/local/share:$SHARE" \
        XDG_CACHE_HOME="$SYSTEM/root" \
        LIVE_CONFIG_DEBUG="${LIVE_CONFIG_DEBUG:-false}" \
        MINIOS_DEBUG_CMDLINE_FILE="$WORK/cmdline" \
        "$BASH" "$WORK/frontend" "$BUNDLES" >"$WORK/refresh.output" 2>&1 || result=$?
    cat "$WORK/refresh.output"
    return "$result"
}

consumer() {
    env LC_ALL=C HOME="$SYSTEM/root" \
        XDG_DATA_HOME="$SYSTEM/root" XDG_DATA_DIRS="$SYSTEM/usr/local/share:$SHARE" \
        XDG_CONFIG_HOME="$SYSTEM/root" XDG_CONFIG_DIRS="$SYSTEM/etc/xdg" \
        XDG_CACHE_HOME="$SYSTEM/root" GIO_USE_VFS=local GSETTINGS_BACKEND=memory "$@"
}

write_schema() {
    local tree=$1 name=$2
    mkdir -p "$tree/usr/share/glib-2.0/schemas"
    cat >"$tree/usr/share/glib-2.0/schemas/org.minios.cache.$name.gschema.xml" <<EOF
<schemalist>
  <schema id="org.minios.cache.$name" path="/org/minios/cache/$name/">
    <key name="value" type="s"><default>'$name'</default></key>
  </schema>
</schemalist>
EOF
}

write_application() {
    local tree=$1 name=$2 data_prefix=$3
    mkdir -p "$tree/usr/share/mime/packages" "$tree/$data_prefix/share/applications"
    cat >"$tree/usr/share/mime/packages/$name.xml" <<EOF
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="application/x-minios-$name">
    <glob pattern="*.minios-$name"/>
  </mime-type>
</mime-info>
EOF
    cat >"$tree/$data_prefix/share/applications/minios-$name.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=MiniOS cache test $name
Exec=/bin/true
MimeType=application/x-minios-$name;
EOF
    printf 'Fixture contents\n' >"$WORK/document.minios-$name"
}

write_icon() {
    local tree=$1 name=$2
    mkdir -p "$tree/usr/share/icons/hicolor/48x48/apps"
    printf '<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48"/>\n' \
        >"$tree/usr/share/icons/hicolor/48x48/apps/$name.svg"
}

write_theme_index() {
    cat >"$1/index.theme" <<'EOF'
[Icon Theme]
Name=MiniOS cache theme
Directories=48x48/apps

[48x48/apps]
Size=48
Type=Fixed
Context=Applications
EOF
}

@test "GSettings sees added and removed schemas across refreshes in the same root" {
    require_tools gsettings
    link_cache_writers glib-compile-schemas
    write_schema "$SYSTEM" retained
    run refresh
    [ "$status" -eq 0 ]
    run consumer gsettings get org.minios.cache.retained value
    [ "$status" -eq 0 ]
    [ "$output" = "'retained'" ]

    module="$BUNDLES/05-extra schemas.sb"
    write_schema "$module" added
    cp -a "$module/usr/." "$SYSTEM/usr/"
    run refresh
    [ "$status" -eq 0 ]
    run consumer gsettings get org.minios.cache.added value
    [ "$status" -eq 0 ]
    [ "$output" = "'added'" ]

    rm "$SHARE/glib-2.0/schemas/org.minios.cache.added.gschema.xml"
    rm -r "$module"
    run refresh
    [ "$status" -eq 0 ]
    run consumer gsettings list-schemas
    [ "$status" -eq 0 ]
    [[ "$output" == *org.minios.cache.retained* ]]
    [[ "$output" != *org.minios.cache.added* ]]
}

@test "runtime selection inspects the layer but regenerates from the remaining root" {
    local module="$BUNDLES/90-new app.sb" selector="$ROOT/frontend/module-cache-groups.sh"
    mkdir -p "$module/usr/share/doc/example" "$module/opt/vendor/lib"
    write_schema "$SYSTEM" retained
    link_cache_writers glib-compile-schemas
    run bash "$selector" "$module"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    MINIOS_CACHE_GROUPS= run refresh
    [ "$status" -eq 0 ]
    [ ! -e "$WORK/calls/ldconfig" ]
    [ ! -e "$SHARE/glib-2.0/schemas/gschemas.compiled" ]

    touch "$module/opt/vendor/lib/libfixture.so.2"
    run bash "$selector" "$module"
    [ "$output" = ldconfig ]
    rm "$module/opt/vendor/lib/libfixture.so.2"
    touch "$module/.wh.usr"
    run bash "$selector" "$module"
    [ "$output" = all ]
    rm "$module/.wh.usr"
    write_schema "$module" attached
    cp -a "$module/usr/." "$SYSTEM/usr/"
    selection=$(bash "$selector" "$module")
    [ "$selection" = schemas ]
    MINIOS_CACHE_GROUPS="$selection" run refresh
    [ "$status" -eq 0 ]
    grep -aq attached "$SHARE/glib-2.0/schemas/gschemas.compiled"
    rm -r "$module"
    rm "$SHARE/glib-2.0/schemas/"*attached*.xml
    MINIOS_CACHE_GROUPS="$selection" run refresh
    [ "$status" -eq 0 ]
    grep -aq retained "$SHARE/glib-2.0/schemas/gschemas.compiled"
    run grep -aq attached "$SHARE/glib-2.0/schemas/gschemas.compiled"
    [ "$status" -eq 1 ]
    [ ! -e "$WORK/calls/ldconfig" ]
}

@test "schema refresh prefers the native compiler when a foreign triplet sorts first" {
    write_schema "$SYSTEM" retained
    foreign="$SYSTEM/usr/lib/i386-linux-gnu/glib-2.0"
    native="$SYSTEM/usr/lib/x86_64-linux-gnu/glib-2.0"
    mkdir -p "$foreign" "$native"
    cat >"$foreign/glib-compile-schemas" <<'EOF'
#!/bin/bash
: >"$TEST_WORK/calls/foreign-compiler"
exit 98
EOF
    cat >"$native/glib-compile-schemas" <<'EOF'
#!/bin/bash
printf '%s\n' native >"${!#}/gschemas.compiled"
EOF
    chmod +x "$foreign/glib-compile-schemas" "$native/glib-compile-schemas"
    # Debian's native glib compiler on PATH links to its multiarch binary.
    ln -s "$native/glib-compile-schemas" "$BIN/glib-compile-schemas"

    run refresh
    [ "$status" -eq 0 ]
    [ "$(<"$SHARE/glib-2.0/schemas/gschemas.compiled")" = native ]
    [ ! -e "$WORK/calls/foreign-compiler" ]

    rm "$BIN/glib-compile-schemas" "$SHARE/glib-2.0/schemas/gschemas.compiled"
    mock_tool dpkg '
        [[ $# == 1 && $1 == --print-architecture ]] || exit 98
        printf "%s\n" amd64
    '
    run refresh
    [ "$status" -eq 0 ]
    [ "$(<"$SHARE/glib-2.0/schemas/gschemas.compiled")" = native ]
    [ ! -e "$WORK/calls/foreign-compiler" ]

    # A 32-bit userspace can run on a 64-bit kernel; dpkg, not uname,
    # determines which multiarch compiler is native.
    rm "$SHARE/glib-2.0/schemas/gschemas.compiled"
    mock_tool uname '
        if [[ $1 == -m ]]; then printf "%s\n" x86_64; else printf "%s\n" 6.12.0-fixture; fi
    '
    mock_tool dpkg '
        [[ $# == 1 && $1 == --print-architecture ]] || exit 98
        printf "%s\n" i386
    '
    cat >"$foreign/glib-compile-schemas" <<'EOF'
#!/bin/bash
printf '%s\n' i386 >"${!#}/gschemas.compiled"
EOF
    cat >"$native/glib-compile-schemas" <<'EOF'
#!/bin/bash
: >"$TEST_WORK/calls/wrong-amd64-compiler"
exit 98
EOF
    run refresh
    [ "$status" -eq 0 ]
    [ "$(<"$SHARE/glib-2.0/schemas/gschemas.compiled")" = i386 ]
    [ ! -e "$WORK/calls/wrong-amd64-compiler" ]
}

@test "GIO sees MIME types and desktop handlers attach and detach while retained entries survive" {
    require_tools gio
    link_cache_writers update-mime-database update-desktop-database
    write_application "$SYSTEM" retained usr
    run refresh
    [ "$status" -eq 0 ]
    run consumer gio mime application/x-minios-retained
    [ "$status" -eq 0 ]
    [[ "$output" == *minios-retained.desktop* ]]

    module="$BUNDLES/05-local applications.sb"
    write_application "$module" attached usr/local
    cp -a "$module/usr/." "$SYSTEM/usr/"
    run refresh
    [ "$status" -eq 0 ]
    run consumer gio info -a standard::content-type "$WORK/document.minios-attached"
    [ "$status" -eq 0 ]
    [[ "$output" == *'standard::content-type: application/x-minios-attached'* ]]
    run consumer gio mime application/x-minios-attached
    [ "$status" -eq 0 ]
    [[ "$output" == *minios-attached.desktop* ]]
    local_cache="$SYSTEM/usr/local/share/applications/mimeinfo.cache"
    grep -Fq 'application/x-minios-attached=minios-attached.desktop;' "$local_cache"

    rm "$SHARE/mime/packages/attached.xml" \
        "$SYSTEM/usr/local/share/applications/minios-attached.desktop"
    rm -r "$module"
    run refresh
    [ "$status" -eq 0 ]
    run consumer gio info -a standard::content-type "$WORK/document.minios-attached"
    [ "$status" -eq 0 ]
    [[ "$output" != *'standard::content-type: application/x-minios-attached'* ]]
    run consumer gio mime application/x-minios-attached
    [ "$status" -eq 0 ]
    [[ "$output" != *minios-attached.desktop* ]]
    if [ -f "$local_cache" ]; then
        run grep -Fq minios-attached.desktop "$local_cache"
        [ "$status" -eq 1 ]
    fi
    run consumer gio mime application/x-minios-retained
    [ "$status" -eq 0 ]
    [[ "$output" == *minios-retained.desktop* ]]
}

@test "the real icon cache retains its base icon and drops the detached icon" {
    link_cache_writers gtk-update-icon-cache
    write_icon "$SYSTEM" minios-cache-retained
    theme="$SHARE/icons/hicolor"
    write_theme_index "$theme"
    printf 'keep me\n' >"$theme/unrelated file"
    run refresh
    [ "$status" -eq 0 ]
    gtk-update-icon-cache -v "$theme"
    grep -aqF minios-cache-retained "$theme/icon-theme.cache"

    module="$BUNDLES/05-icons.sb"
    write_icon "$module" minios-cache-attached
    cp -a "$module/usr/." "$SYSTEM/usr/"
    # Same theme name under a different prefix must not be refreshed.
    other="$SYSTEM/usr/local/share/icons/hicolor"
    mkdir -p "$other"
    printf 'untouched' >"$other/icon-theme.cache"
    extra='usr/local/share/icons/Extra Theme'
    mkdir -p "$module/$extra" "$SYSTEM/$extra"
    printf 'stale' >"$SYSTEM/$extra/icon-theme.cache"
    selection=$(bash "$ROOT/frontend/module-cache-groups.sh" "$module")
    [ "$selection" = "$(printf '%s\n' usr/share/icons/hicolor "$extra")" ]
    MINIOS_CACHE_GROUPS="$selection" run refresh
    [ "$status" -eq 0 ]
    gtk-update-icon-cache -v "$theme"
    grep -aqF minios-cache-attached "$theme/icon-theme.cache"
    [ ! -e "$SYSTEM/$extra/icon-theme.cache" ]
    [ "$(<"$other/icon-theme.cache")" = untouched ]

    rm "$theme/48x48/apps/minios-cache-attached.svg"
    rm -r "$module"
    MINIOS_CACHE_GROUPS="$selection" run refresh
    [ "$status" -eq 0 ]
    gtk-update-icon-cache -v "$theme"
    grep -aqF minios-cache-retained "$theme/icon-theme.cache"
    run grep -aqF minios-cache-attached "$theme/icon-theme.cache"
    [ "$status" -eq 1 ]
    [ "$(<"$theme/unrelated file")" = 'keep me' ]
    [ "$(<"$other/icon-theme.cache")" = untouched ]
    run refresh
    [ "$status" -eq 0 ]
    [ ! -e "$other/icon-theme.cache" ]
}

@test "GdkPixbuf uses a refreshed Debian multiarch loaders.cache after attach and detach" {
    require_tools dpkg-architecture gdk-pixbuf-thumbnailer
    link_cache_writers update-mime-database
    triplet=$(dpkg-architecture -qDEB_BUILD_MULTIARCH)
    pixbuf="/usr/lib/$triplet/gdk-pixbuf-2.0"
    query="$pixbuf/gdk-pixbuf-query-loaders"
    if [ ! -x "$query" ]; then
        query=$(command -v gdk-pixbuf-query-loaders) || skip "GdkPixbuf query utility is not installed"
    fi
    host_loader="$pixbuf/2.10.0/loaders/libpixbufloader-xpm.so"
    [ -f "$host_loader" ] || skip "the GdkPixbuf XPM module is not installed"
    cache="$SYSTEM$pixbuf/2.10.0/loaders.cache"
    mkdir -p "$SYSTEM$pixbuf/2.10.0/loaders"
    # GdkPixbuf on recent GLib builds uses shared MIME data to select its
    # loader. The consumer must resolve XPM within the same isolated root.
    mkdir -p "$SHARE/mime/packages"
    cat >"$SHARE/mime/packages/xpm.xml" <<'EOF'
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="image/x-xpixmap">
    <glob pattern="*.xpm"/>
    <magic priority="50">
      <match type="string" value="/* XPM */" offset="0"/>
    </magic>
  </mime-type>
</mime-info>
EOF
    {
        printf '#!/bin/bash\n'
        # A copied native binary still has a compiled-in system cache path.
        # Refuse to invoke it in write mode without an isolated cache path.
        cat <<'EOF'
for arg; do
    if [[ "$arg" == --update-cache && ${GDK_PIXBUF_MODULE_FILE:-} != "$TEST_WORK/system/"* ]]; then
        printf '%s\n' 'query-loaders was given an unisolated cache path' >&2
        exit 98
    fi
done
EOF
        printf 'exec %q "$@"\n' "$query"
    } >"$SYSTEM$pixbuf/gdk-pixbuf-query-loaders"
    chmod +x "$SYSTEM$pixbuf/gdk-pixbuf-query-loaders"
    cat >"$WORK/icon.xpm" <<'EOF'
/* XPM */
static char *icon[] = {
"2 2 2 1",
". c #ff0000",
"+ c #0000ff",
".+",
"+."
};
EOF
    run refresh
    [ "$status" -eq 0 ]
    [ -s "$cache" ]
    run grep -Fq libpixbufloader-xpm.so "$cache"
    [ "$status" -eq 1 ]

    module="$BUNDLES/05-xpm loader.sb"
    mkdir -p "$module$pixbuf/2.10.0/loaders"
    cp "$host_loader" "$module$pixbuf/2.10.0/loaders/"
    cp -a "$module/usr/." "$SYSTEM/usr/"
    run refresh
    [ "$status" -eq 0 ]
    grep -Fq "$SYSTEM$host_loader" "$cache"
    run consumer env GDK_PIXBUF_MODULE_FILE="$cache" \
        gdk-pixbuf-thumbnailer -s 16 "$WORK/icon.xpm" "$WORK/thumbnail.png"
    [ "$status" -eq 0 ]
    [ -s "$WORK/thumbnail.png" ]

    rm "$SYSTEM$host_loader"
    rm -r "$module"
    run refresh
    [ "$status" -eq 0 ]
    [ -s "$cache" ]
    run grep -Fq libpixbufloader-xpm.so "$cache"
    [ "$status" -eq 1 ]
    run consumer env GDK_PIXBUF_MODULE_FILE="$cache" \
        gdk-pixbuf-thumbnailer -s 16 "$WORK/icon.xpm" "$WORK/detached.png"
    [ ! -e "$WORK/detached.png" ]
}

@test "missing optional generators do not stop refresh of an existing desktop tree" {
    write_schema "$SYSTEM" retained
    write_application "$SYSTEM" retained usr
    write_icon "$SYSTEM" minios-cache-retained
    write_theme_index "$SHARE/icons/hicolor"
    mkdir -p "$SYSTEM/usr/lib/i386-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders"
    run refresh
    [ "$status" -eq 0 ]
    [ -f "$WORK/calls/ldconfig" ]
    [[ "$output" != *'command not found'* ]]
    [ ! -e "$SHARE/glib-2.0/schemas/gschemas.compiled" ]
    [ ! -e "$SHARE/mime/mime.cache" ]
    [ ! -e "$SHARE/icons/hicolor/icon-theme.cache" ]
}

mock_kernel_tools() {
    mkdir "$WORK/kmod-index"
    mock_tool depmod 'printf "%s\n" "$@" >>"$TEST_WORK/calls/depmod"'
    mock_tool modinfo '
        case "$#:$1:$2:$3" in
            3:-F:name:/*)
                printf "%s\n" "$3" >>"$TEST_WORK/calls/modinfo"
                cat "$3"
                ;;
            4:-F:filename:--)
                printf "%s\n" "$4" >>"$TEST_WORK/calls/kmod-lookups"
                cat "$TEST_WORK/kmod-index/$4"
                ;;
            *) exit 98 ;;
        esac
    '
    mock_tool modprobe 'printf "%s\n" "$@" >>"$TEST_WORK/calls/modprobe"'
    mock_tool insmod '
        printf "%s\n" "$@" >>"$TEST_WORK/calls/insmod"
        printf "%s\n" "unexpected direct module insertion" >&2
        exit 98
    '
}

write_kernel_module() {
    local filename=$1 name=$2
    printf '%s\n' "$name" >"$module/$relative/$filename"
    cp "$module/$relative/$filename" "$SYSTEM/$relative/"
}

@test "runtime kernel refresh never reloads a manually unloaded driver from another bundle" {
    mock_kernel_tools
    relative="usr/lib/modules/$kernel/extra"
    mkdir -p "$SYSTEM/$relative"
    for driver in first second; do
        module="$BUNDLES/$driver.sb"
        mkdir -p "$module/$relative"
        write_kernel_module "$driver.ko" "$driver"
        printf '%s\n' "$SYSTEM/$relative/$driver.ko" >"$WORK/kmod-index/$driver"
    done
    MINIOS_DRIVER_BUNDLE="$BUNDLES/second.sb" run refresh
    [ "$status" -eq 0 ]
    [ "$(<"$WORK/calls/modprobe")" = $'--use-blacklist\n--\nsecond' ]
    rm -r "$module" "$SYSTEM/$relative/second.ko" "$WORK/calls/modprobe" "$WORK/calls/depmod"
    MINIOS_DRIVER_BUNDLE= run refresh
    [ "$status" -eq 0 ]
    [ -s "$WORK/calls/depmod" ]
    [ ! -e "$WORK/calls/modprobe" ]
}

@test "merged-/usr delegates normal modules to kmod with blacklisting and reports unsafe renames" {
    mock_kernel_tools
    relative="usr/lib/modules/$kernel/extra drivers"
    module="$BUNDLES/05-extra drivers.sb"
    mkdir -p "$SYSTEM/$relative" "$module/$relative" \
        "$BUNDLES/00-core.sb/$relative" "$BUNDLES/01-kernel.sb/$relative"
    ln -s usr/lib "$SYSTEM/lib"
    ln -s usr/lib "$module/lib"
    write_kernel_module 'normal-driver.ko.xz' normal_driver
    write_kernel_module 'renamed driver.ko.zst' actual_driver
    write_kernel_module 'other file.txt' unrelated_file
    printf '%s\n' boot_core >"$BUNDLES/00-core.sb/$relative/boot-core.ko"
    printf '%s\n' boot_kernel >"$BUNDLES/01-kernel.sb/$relative/boot-kernel.ko"
    cp "$BUNDLES/00-core.sb/$relative/boot-core.ko" \
        "$BUNDLES/01-kernel.sb/$relative/boot-kernel.ko" "$SYSTEM/$relative/"
    # kmod may report the equivalent path through the /lib alias.
    printf '%s\n' "$SYSTEM/${relative#usr/}/normal-driver.ko.xz" >"$WORK/kmod-index/normal_driver"

    run refresh
    [ ! -e "$WORK/calls/insmod" ]
    [ "$status" -ne 0 ]
    [ "$(<"$WORK/calls/depmod")" = "$(printf '%s\n' -a "$kernel")" ]
    [ "$(wc -l <"$WORK/calls/modinfo")" -eq 2 ]
    for file in 'normal-driver.ko.xz' 'renamed driver.ko.zst'; do
        grep -Fxq "$SYSTEM/$relative/$file" "$WORK/calls/modinfo"
    done
    [ "$(<"$WORK/calls/kmod-lookups")" = normal_driver ]
    [ "$(<"$WORK/calls/modprobe")" = $'--use-blacklist\n--\nnormal_driver' ]
    grep -Fq "not loading $SYSTEM/$relative/renamed driver.ko.zst: indexed name 'renamed driver' differs from module name 'actual_driver'" \
        "$LOG/minios-update-cache.errors.log"
}

@test "kernel refresh uses kmod's default module directory on usr-only systems" {
    mock_kernel_tools
    relative="usr/lib/modules/$kernel/extra drivers"
    module="$BUNDLES/05-extra drivers.sb"
    mkdir -p "$SYSTEM/$relative" "$module/$relative"
    write_kernel_module 'normal-driver.ko' normal_driver
    printf '%s\n' "$SYSTEM/$relative/normal-driver.ko" >"$WORK/kmod-index/normal_driver"

    run refresh
    [ ! -e "$WORK/calls/insmod" ]
    [ "$status" -eq 0 ]
    [ "$(<"$WORK/calls/depmod")" = "$(printf '%s\n' -a "$kernel")" ]
    [ "$(<"$WORK/calls/modinfo")" = "$SYSTEM/$relative/normal-driver.ko" ]
    [ "$(<"$WORK/calls/kmod-lookups")" = normal_driver ]
    [ "$(<"$WORK/calls/modprobe")" = $'--use-blacklist\n--\nnormal_driver' ]
}

@test "kernel refresh refuses a matching name that kmod resolves to a different file" {
    mock_kernel_tools
    relative="usr/lib/modules/$kernel/extra drivers"
    module="$BUNDLES/05-extra drivers.sb"
    mkdir -p "$SYSTEM/$relative" "$module/$relative"
    write_kernel_module 'normal-driver.ko' normal_driver
    cp "$SYSTEM/$relative/normal-driver.ko" "$SYSTEM/$relative/other-copy.ko"
    printf '%s\n' "$SYSTEM/$relative/other-copy.ko" >"$WORK/kmod-index/normal_driver"

    run refresh
    [ ! -e "$WORK/calls/insmod" ]
    [ ! -e "$WORK/calls/modprobe" ]
    [ "$status" -ne 0 ]
    [ "$(<"$WORK/calls/kmod-lookups")" = normal_driver ]
    grep -Fq "not loading $SYSTEM/$relative/normal-driver.ko: kmod does not resolve 'normal_driver' to this file" \
        "$LOG/minios-update-cache.errors.log"
}

@test "a generator failure is logged and produces a nonzero helper status" {
    write_schema "$SYSTEM" retained
    mock_tool glib-compile-schemas 'printf "%s\n" "fixture schema generator failed" >&2; exit 42'
    run refresh
    [ "$status" -ne 0 ]
    [[ "$output" == *'glib-compile-schemas'* ]]
    [[ "$output" == *'fixture schema generator failed'* ]]
    grep -F 'glib-compile-schemas' "$LOG/minios-update-cache.errors.log" |
        grep -Fq 'failed (exit 42)'
}

@test "a background generator failure propagates after successful foreground generation" {
    write_schema "$SYSTEM" retained
    mock_tool glib-compile-schemas 'printf "%s\n" complete >"${!#}/gschemas.compiled"'
    mock_tool fc-cache 'exit 42'
    run refresh
    [ "$status" -ne 0 ]
    grep -F 'fc-cache' "$LOG/minios-update-cache.errors.log" |
        grep -Fq 'failed (exit 42)'
    [ "$(<"$SHARE/glib-2.0/schemas/gschemas.compiled")" = complete ]
}

@test "Fontconfig uses its configured directories; only X11 font directories get X11 indexes" {
    require_tools fc-cache fc-cat fc-match
    font=$(fc-match -f '%{file}' sans)
    [ -f "$font" ] || skip "no font fixture available"
    mkdir -p "$WORK/custom-fonts" "$WORK/fc-cache" \
        "$SHARE/fonts/"{X11/misc,X11/encodings,TTF,default/TTF} \
        "$SYSTEM/usr/X11R6/lib/X11/fonts/TTF"
    cp "$font" "$WORK/custom-fonts/fixture.${font##*.}"
    cat >"$WORK/fonts.conf" <<EOF
<fontconfig>
  <dir>$WORK/custom-fonts</dir>
  <cachedir>$WORK/fc-cache</cachedir>
</fontconfig>
EOF
    mock_tool fc-cache 'export FONTCONFIG_FILE="$TEST_WORK/fonts.conf"; exec '"$(command -v fc-cache)"' "$@"'
    for tool in mkfontscale mkfontdir; do
        mock_tool "$tool" 'printf "%s %s\n" "${0##*/}" "$1" >>"$TEST_WORK/calls/xfonts"'
    done
    run refresh
    [ "$status" -eq 0 ]
    caches=("$WORK/fc-cache/"*.cache-*)
    fc-cat "${caches[@]}" | grep -Fq "\"fixture.${font##*.}\""
    [ "$(<"$WORK/calls/xfonts")" = "$(printf '%s %s\n' mkfontscale "$SHARE/fonts/X11/misc" mkfontdir "$SHARE/fonts/X11/misc")" ]
}

@test "refresh waits for generators and creates public caches under a private umask" {
    write_schema "$SYSTEM" retained
    mkdir -p "$SYSTEM/var/cache/fontconfig"
    link_tools sleep
    mock_tool glib-compile-schemas '
        printf "%s\n" called >>"$TEST_WORK/calls/schemas"
        printf "%s\n" complete >"${!#}/gschemas.compiled"
    '
    mock_tool fc-cache '
        printf "%s\n" called >>"$TEST_WORK/calls/fonts"
        sleep 0.4
        printf "%s\n" complete >"$TEST_WORK/system/var/cache/fontconfig/fixture.cache"
    '
    umask 077
    run refresh
    [ "$status" -eq 0 ]
    for cache in "$SHARE/glib-2.0/schemas/gschemas.compiled" "$SYSTEM/var/cache/fontconfig/fixture.cache"; do
        [ "$(<"$cache")" = complete ]
        [ "$(stat -c %a "$cache")" = 644 ]
    done
    [ "$(grep -cx called "$WORK/calls/schemas")" -eq 1 ]
    [ "$(grep -cx called "$WORK/calls/fonts")" -eq 1 ]
    [ ! -e "$LOG/minios-update-cache.trace.log" ]
}

@test "debug capture writes a private trace only when enabled" {
    LIVE_CONFIG_DEBUG=true run refresh
    [ "$status" -eq 0 ]
    [ -s "$LOG/minios-update-cache.trace.log" ]
    [ "$(stat -c %a "$LOG/minios-update-cache.trace.log")" = 600 ]
}
