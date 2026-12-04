#!/usr/bin/env bats

setup() {
    ROOT=$(CDPATH= cd -- "$BATS_TEST_DIRNAME/.." && pwd)
    MERGER=${MERGE_C_BINARY:-$ROOT/build/minios-update-dpkg-merge}
    FRONTEND=$ROOT/frontend/minios-update-dpkg
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/minios-dpkg-merge-test.XXXXXX")
    mkdir -p "$WORK/info"
    : >"$WORK/empty"
    cat >"$WORK/base.status" <<'STATUS'
Package: corepkg
Status: install ok installed
Architecture: amd64
Version: 1.0

Package: shared
Status: install ok installed
Architecture: amd64
Version: 1.0

STATUS
    cat >"$WORK/extra.status" <<'STATUS'
Package: shared
Status: install ok installed
Architecture: amd64
Version: 2.0

Package: vlc-bin
Status: install ok installed
Architecture: amd64
Version: 3.0

STATUS
    cat "$WORK/base.status" "$WORK/extra.status" >"$WORK/modules-old"
}

teardown() {
    rm -rf -- "$WORK"
}

prepare_refresh() {
    # Relocate the real frontend's system paths to a disposable root.
    db="$WORK/var/lib/dpkg"; bundles="$WORK/run/initramfs/memory/bundles"
    inventory="$WORK/run/initramfs/minios-aufs-branches"
    mkdir -p "$db" "$WORK/changes" "$WORK/usr/lib/live" "$WORK/usr/bin"
    mkdir -p "$bundles"/{core,extra}/var/lib/dpkg
    ln -s "$MERGER" "$WORK/usr/lib/live/minios-update-dpkg-merge"
    if [ "${1:-}" != legacy ]; then
        ln -s "$ROOT/build/minios-dpkg-state" "$WORK/usr/bin/minios-dpkg-state"
    fi
    echo 'minios_debug_enabled() { return 1; }' >"$WORK/usr/lib/live/config.sh"
    sed -e "s@^DPKG_DIR=/@DPKG_DIR=$WORK/@" -e "s@/usr/lib/live/@$WORK/usr/lib/live/@g" \
        -e "s@/usr/bin/minios-dpkg-state@$WORK/usr/bin/minios-dpkg-state@g" \
        -e "s@/run/@$WORK/run/@g" -e "s@locked / @locked $WORK @" \
        -e "s@/sys/fs/aufs/@$WORK/aufs/@g" \
        -e 's/"$(id -u)"/0/' "$FRONTEND" >"$WORK/refresh"
    chmod +x "$WORK/refresh"
}

@test "an upgraded live-config boots legacy modules without converting persistence" {
    prepare_refresh legacy
    cp "$WORK/base.status" "$bundles/core/var/lib/dpkg/status"
    cp "$WORK/extra.status" "$bundles/extra/var/lib/dpkg/status"
    printf '/memory/bundles/extra=rr+wh\n/memory/bundles/core=rr+wh\n' >"$inventory"
    cp "$WORK/base.status" "$db/status"
    mkdir -p "$db/updates" "$db/.minios-merge/pending"
    touch "$db/updates/0000" "$db/.minios-merge/pending/status"
    "$WORK/refresh" "$bundles" "$WORK/changes" simple
    [ ! -e "$db/lock" ]
    "$MERGER" locked "$WORK" "$WORK/refresh" "$bundles" "$WORK/changes" simple
    "$MERGER" locked "$WORK" env MINIOS_DPKG_LOCKED=1 "$WORK/refresh" "$bundles" "$WORK/changes" simple
    cmp "$WORK/base.status" "$db/status"
    [ -f "$db/updates/0000" ]
    [ -f "$db/.minios-merge/pending/status" ]
    run "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [[ $status != 0 && $output == *'Pending dpkg updates'* ]]
    rm "$db/updates/0000"
    run "$MERGER" locked "$WORK" env -u MINIOS_DPKG_FRONTEND_FD -u MINIOS_DPKG_DB_FD \
        "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [[ $status != 0 && $output == *'dpkg database is busy'* ]]

    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    grep -qx 'Package: vlc-bin' "$db/status"
    grep -qx 'Package: corepkg' "$db/status"
    mkdir -p "$WORK/changes/var/lib/dpkg"
    sed -i '/Package: corepkg/,/^$/s/install ok installed/hold ok installed/' "$db/status"
    ln "$db/status" "$WORK/changes/var/lib/dpkg/status"
    "$WORK/refresh" "$bundles" "$WORK/changes"
    grep -qx 'Status: hold ok installed' "$db/status"
    cp "$db/status" "$WORK/before"
    "$ROOT/build/minios-dpkg-state" split /dev/null "$WORK/extra.status" "$bundles/extra/var/lib/dpkg/status.d"
    run "$WORK/refresh" "$bundles" "$WORK/changes" simple
    [[ $status != 0 && $output == *'mixed legacy and format-1'* ]]
    cmp "$WORK/before" "$db/status"
}

use_v5_mountinfo() {
    # Read a kernel mountinfo fixture with Bionic's findmnt. v5 does not
    # write minios-aufs-branches, and mounts the bundles below /memory.
    V5_MOUNTINFO=$WORK/mountinfo
    export V5_MOUNTINFO
    printf '35 29 0:27 / / rw,relatime - %s %s rw,%s\n' "$1" "$1" "$2" >"$V5_MOUNTINFO"
    findmnt() { command findmnt --tab-file "$V5_MOUNTINFO" "$@"; }
    export -f findmnt
}

@test "markerless v5 AUFS uses active branches and reconciles unbaselined persistence" {
    prepare_refresh legacy
    sed '/^Package: corepkg$/aDescription: current module description' "$WORK/base.status" \
        >"$bundles/core/var/lib/dpkg/status"
    cp "$WORK/extra.status" "$bundles/extra/var/lib/dpkg/status"
    mkdir -p "$WORK/aufs/si_42" "$WORK/run/initramfs/memory/changes/var/lib/dpkg/info"
    changes="$WORK/run/initramfs/memory/changes"
    printf '/memory/changes=rw\n' >"$WORK/aufs/si_42/br0"
    printf '/memory/bundles/extra=rr+wh\n' >"$WORK/aufs/si_42/br1"
    printf '/memory/bundles/core=rr+wh\n' >"$WORK/aufs/si_42/br2"
    use_v5_mountinfo aufs 'si=42'
    mkdir -p "$bundles/inactive/var/lib/dpkg/status.d"
    sed '/^Package: corepkg$/,/^$/s/Status: install ok installed/Status: hold ok installed/;
        /^Package: corepkg$/aDescription: former module description' "$WORK/base.status" >"$db/status"
    cat >>"$db/status" <<'STATUS'
Package: localpkg
Status: install ok installed
Architecture: amd64
Version: 3.0

Package: wanted
Status: hold ok not-installed

Package: stale
Status: install ok installed
Architecture: amd64
Version: 9.0

STATUS
    touch "$changes/var/lib/dpkg/info/localpkg.list"
    ln "$db/status" "$changes/var/lib/dpkg/status"
    "$WORK/refresh" "$bundles" "$changes" merged
    grep -qx 'Package: wanted' "$db/status"
    grep -qx 'Package: localpkg' "$db/status"
    grep -qx 'Package: vlc-bin' "$db/status"
    ! grep -qx 'Package: stale' "$db/status"
    grep -qx 'Status: hold ok installed' "$db/status"
    grep -qx 'Description: current module description' "$db/status"
    ! grep -qx 'Description: former module description' "$db/status"
    cp "$db/status" "$WORK/first"
    ln -f "$db/status" "$changes/var/lib/dpkg/status"
    "$WORK/refresh" "$bundles" "$changes" merged
    cmp "$WORK/first" "$db/status"
}

@test "markerless v5 OverlayFS handles overlapping residual and installed module records" {
    prepare_refresh legacy
    cat >"$bundles/core/var/lib/dpkg/status" <<'STATUS'
Package: residual
Status: deinstall ok not-installed

Package: installed
Status: install ok installed
Architecture: amd64
Version: 1.0

Package: selected
Status: hold ok not-installed
Architecture: amd64

STATUS
    cat >"$bundles/extra/var/lib/dpkg/status" <<'STATUS'
Package: residual
Status: hold ok not-installed

Package: installed
Status: hold ok not-installed
Architecture: amd64

Package: selected
Status: install ok installed
Architecture: amd64
Version: 2.0

STATUS
    use_v5_mountinfo overlay 'lowerdir=/memory/bundles/extra:/memory/bundles/core,upperdir=/memory/changes/changes,workdir=/memory/changes/workdir'
    changes="$WORK/run/initramfs/memory/changes"
    mkdir -p "$changes"/{changes,workdir}
    "$WORK/refresh" "$bundles" "$changes/changes" merged
    [ "$(grep -cx 'Package: residual' "$db/status")" -eq 1 ]
    grep -A1 '^Package: residual$' "$db/status" | grep -qx 'Status: hold ok not-installed'
    grep -A3 '^Package: installed$' "$db/status" | grep -qx 'Version: 1.0'
    grep -A3 '^Package: selected$' "$db/status" | grep -qx 'Version: 2.0'
}

prepare_cumulative_refresh() {
    prepare_refresh legacy
    cp "$WORK/base.status" "$bundles/core/var/lib/dpkg/status"
    sed '/^Package: corepkg$/,/^$/d; s/Version: 1.0/Version: 0.9/' \
        "$WORK/base.status" >"$bundles/extra/var/lib/dpkg/status"
    printf '%s\n' 'minios-cumulative-status 1' >"$WORK/marker"
    cp "$WORK/marker" "$bundles/core/var/lib/dpkg/.minios-cumulative-status"
    cp "$WORK/marker" "$bundles/extra/var/lib/dpkg/.minios-cumulative-status"
    printf '/memory/bundles/extra=rr+wh\n/memory/bundles/core=rr+wh\n' >"$inventory"
}

shared_payload() {
    local layer=$1 version=$2
    mkdir -p "$layer/var/lib/dpkg/info" "$layer/usr/share/shared"
    printf '/.\n/usr/share/shared/version\n' >"$layer/var/lib/dpkg/info/shared.list"
    printf '%s\n' "$version" >"$layer/usr/share/shared/version"
}

shared_conffile() {
    local status_file=$1 hash
    hash=$(printf '%s\n' "$2" | md5sum)
    sed -i "/^Package: shared$/,/^$/s/^Version: .*/&\\nConffiles:\\n \\/etc\\/shared.conf ${hash%% *}/" \
        "$status_file"
}

check_shared_version() {
    local file
    for file in "$db/status" "$db/.minios-merge/status.base"; do
        grep -A3 '^Package: shared$' "$file" | grep -qx "Version: $1" || return 1
    done
}

@test "last cumulative status preserves purges and downgrades alongside independent extras" {
    prepare_cumulative_refresh
    mkdir -p "$bundles"/{independent-low,independent-high}/var/lib/dpkg
    sed 's/Package: vlc-bin/Package: independent-low/' "$WORK/extra.status" \
        >"$bundles/independent-low/var/lib/dpkg/status"
    cat "$WORK/base.status" >"$bundles/independent-high/var/lib/dpkg/status"
    sed '/^Package: shared$/,/^$/d; s/Package: vlc-bin/Package: independent-high/' \
        "$WORK/extra.status" >>"$bundles/independent-high/var/lib/dpkg/status"
    shared_payload "$bundles/core" 1.0
    shared_payload "$bundles/independent-low" 2.0
    shared_payload "$bundles/extra" 0.9
    # The highest extra copied an old full status (including the purged
    # package) and even shared.list, but supplies no shared payload.
    mkdir -p "$bundles/independent-high/var/lib/dpkg/info"
    cp "$bundles/core/var/lib/dpkg/info/shared.list" "$bundles/independent-high/var/lib/dpkg/info/"
    printf '/memory/bundles/%s=rr+wh\n' independent-high extra independent-low core >"$inventory"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    ! grep -qx 'Package: corepkg' "$db/status"
    grep -A3 '^Package: shared$' "$db/status" | grep -qx 'Version: 0.9'
    grep -qx 'Package: independent-low' "$db/status"
    grep -qx 'Package: independent-high' "$db/status"
}

@test "independent packages replacing marked payload follow union order rather than version order" {
    prepare_cumulative_refresh
    mkdir -p "$bundles"/{independent-mid,independent-top}/var/lib/dpkg
    # The highest marked status inherits shared 1.0 from the core. Even
    # below that snapshot an independent layer can replace its actual files.
    sed -i 's/Version: 0.9/Version: 1.0/' "$bundles/extra/var/lib/dpkg/status"
    cp "$WORK/extra.status" "$bundles/independent-mid/var/lib/dpkg/status"
    sed 's/Version: 2.0/Version: 0.8/' "$WORK/extra.status" >"$bundles/independent-top/var/lib/dpkg/status"
    shared_payload "$bundles/core" 1.0
    shared_payload "$bundles/independent-mid" 2.0
    printf '/memory/bundles/%s=rr+wh\n' independent-top extra independent-mid core >"$inventory"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    grep -A3 '^Package: shared$' "$db/status" | grep -qx 'Version: 2.0'
    mkdir -p "$WORK/changes/var/lib/dpkg"
    ln "$db/status" "$WORK/changes/var/lib/dpkg/status"
    shared_payload "$bundles/independent-top" 0.8
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    grep -A3 '^Package: shared$' "$db/status" | grep -qx 'Version: 0.8'
    ! grep -qx 'Package: corepkg' "$db/status"
}

@test "conffile and partial package copy-up do not replace the cumulative record or baseline" {
    prepare_cumulative_refresh
    system="$bundles/extra"
    independent="$bundles/independent"
    data="$bundles/data-only"
    mkdir -p "$system"/{var/lib/dpkg/info,etc,usr/bin} \
        "$independent"/{var/lib/dpkg/info,etc,usr/bin,usr/share/shared} "$data/usr/share/shared"
    cp "$WORK/base.status" "$independent/var/lib/dpkg/status"
    shared_conffile "$system/var/lib/dpkg/status" 'system default'
    shared_conffile "$independent/var/lib/dpkg/status" 'old packaged default'
    printf '/.\n/usr/bin/shared\n/usr/share/shared/data\n/usr/share/doc/shared/README\n/etc/shared.conf\n' \
        >"$system/var/lib/dpkg/info/shared.list"
    cp "$system/var/lib/dpkg/info/shared.list" "$independent/var/lib/dpkg/info/"
    printf '0.9\n' >"$system/usr/bin/shared"
    printf '0.9 package data\n' >"$data/usr/share/shared/data"
    printf 'system default\n' >"$system/etc/shared.conf"
    printf 'locally modified\n' >"$independent/etc/shared.conf"
    printf '/memory/bundles/%s=rr+wh\n' independent extra data-only core >"$inventory"

    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9
    mkdir -p "$WORK/changes/var/lib/dpkg"
    ln "$db/status" "$WORK/changes/var/lib/dpkg/status"
    printf '1.0\n' >"$independent/usr/bin/shared"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9

    ln -f "$db/status" "$WORK/changes/var/lib/dpkg/status"
    cp "$system/usr/bin/shared" "$independent/usr/bin/shared"
    cp "$data/usr/share/shared/data" "$independent/usr/share/shared/data"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9

    ln -f "$db/status" "$WORK/changes/var/lib/dpkg/status"
    printf '1.0\n' >"$independent/usr/bin/shared"
    printf '1.0 package data\n' >"$independent/usr/share/shared/data"
    # README is absent from every module, e.g. due to dpkg path-exclude.
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 1.0
    ! grep -qx 'Package: corepkg' "$db/status"
}

@test "a config-only package needs evidence of changed packaged defaults to replace its system version" {
    prepare_cumulative_refresh
    system="$bundles/extra"
    independent="$bundles/independent"
    mkdir -p "$system"/{var/lib/dpkg/info,etc} "$independent"/{var/lib/dpkg/info,etc}
    printf '/.\n/etc/shared.conf\n' >"$system/var/lib/dpkg/info/shared.list"
    cp "$system/var/lib/dpkg/info/shared.list" "$independent/var/lib/dpkg/info/"
    shared_conffile "$system/var/lib/dpkg/status" 'system default'
    printf 'system default\n' >"$system/etc/shared.conf"
    cp "$WORK/base.status" "$independent/var/lib/dpkg/status"
    shared_conffile "$independent/var/lib/dpkg/status" 'new packaged default'
    printf 'locally modified\n' >"$independent/etc/shared.conf"
    printf '/memory/bundles/%s=rr+wh\n' independent extra core >"$inventory"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9

    mkdir -p "$WORK/changes/var/lib/dpkg"
    ln "$db/status" "$WORK/changes/var/lib/dpkg/status"
    cp "$WORK/base.status" "$independent/var/lib/dpkg/status"
    shared_conffile "$independent/var/lib/dpkg/status" 'system default'
    cp "$system/etc/shared.conf" "$independent/etc/shared.conf"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9

    ln -f "$db/status" "$WORK/changes/var/lib/dpkg/status"
    cp "$WORK/base.status" "$independent/var/lib/dpkg/status"
    shared_conffile "$independent/var/lib/dpkg/status" 'new packaged default'
    printf 'new packaged default\n' >"$independent/etc/shared.conf"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 1.0
}

@test "an ordinary package can replace its system version with a complete conffile-only update" {
    prepare_cumulative_refresh
    system="$bundles/extra"
    independent="$bundles/independent"
    shared_payload "$system" 'unchanged binary'
    mkdir -p "$system/etc" "$independent"/{etc,var/lib/dpkg/info,usr/share/shared}
    printf 'system default\n' >"$system/etc/shared.conf"
    printf 'unchanged default\n' >"$system/etc/shared-extra.conf"
    printf '/etc/shared.conf\n/etc/shared-extra.conf\n' >>"$system/var/lib/dpkg/info/shared.list"
    shared_conffile "$system/var/lib/dpkg/status" 'system default'
    extra_hash=$(md5sum <"$system/etc/shared-extra.conf")
    sed -i "/^ \/etc\/shared.conf /a\\ /etc/shared-extra.conf ${extra_hash%% *}" "$system/var/lib/dpkg/status"
    sed 's/Version: 0.9/Version: 1.0/' "$system/var/lib/dpkg/status" >"$independent/var/lib/dpkg/status"
    cp "$system/var/lib/dpkg/info/shared.list" "$independent/var/lib/dpkg/info/"
    cp "$system/usr/share/shared/version" "$independent/usr/share/shared/version"
    cp "$system/etc/shared-extra.conf" "$independent/etc/shared-extra.conf"
    printf '/memory/bundles/%s=rr+wh\n' independent extra core >"$inventory"

    printf 'locally modified\n' >"$independent/etc/shared.conf"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9

    mkdir -p "$WORK/changes/var/lib/dpkg"
    ln "$db/status" "$WORK/changes/var/lib/dpkg/status"
    new_hash=$(printf 'new packaged default\n' | md5sum)
    sed -i "s@^ /etc/shared.conf .*@ /etc/shared.conf ${new_hash%% *}@" "$independent/var/lib/dpkg/status"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9

    ln -f "$db/status" "$WORK/changes/var/lib/dpkg/status"
    printf 'new packaged default\n' >"$independent/etc/shared.conf"
    rm "$independent/etc/shared-extra.conf"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9

    ln -f "$db/status" "$WORK/changes/var/lib/dpkg/status"
    cp "$system/etc/shared-extra.conf" "$independent/etc/shared-extra.conf"
    rm "$independent/usr/share/shared/version"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 0.9

    ln -f "$db/status" "$WORK/changes/var/lib/dpkg/status"
    cp "$system/usr/share/shared/version" "$independent/usr/share/shared/version"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    check_shared_version 1.0
}

@test "wholly unmarked legacy status keeps the historical highest-version merge" {
    prepare_refresh legacy
    cp "$WORK/extra.status" "$bundles/core/var/lib/dpkg/status"
    cp "$WORK/base.status" "$bundles/extra/var/lib/dpkg/status"
    shared_payload "$bundles/core" 2.0
    shared_payload "$bundles/extra" 1.0
    printf '/memory/bundles/%s=rr+wh\n' extra core >"$inventory"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    grep -A3 '^Package: shared$' "$db/status" | grep -qx 'Version: 2.0'
}

@test "cumulative legacy status keeps a persisted hold and ignores persistence markers" {
    prepare_cumulative_refresh
    changes_db="$WORK/changes/var/lib/dpkg"
    mkdir -p "$changes_db"
    sed '/^Package: shared$/,/^$/s/Status: install ok installed/Status: hold ok installed/' \
        "$WORK/base.status" >"$db/status"
    ln "$db/status" "$changes_db/status"
    printf 'invalid persistence marker\n' >"$changes_db/.minios-cumulative-status"
    ln "$changes_db/.minios-cumulative-status" "$db/.minios-cumulative-status"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    ! grep -qx 'Package: corepkg' "$db/status"
    grep -A3 '^Package: shared$' "$db/status" | grep -qx 'Version: 0.9'
    grep -A1 '^Package: shared$' "$db/status" | grep -qx 'Status: hold ok installed'
    cmp "$bundles/extra/var/lib/dpkg/status" "$db/.minios-merge/status.base"
    ln -f "$db/status" "$changes_db/status"
    cp "$db/status" "$WORK/before"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    cmp "$WORK/before" "$db/status"
}

@test "merged refresh rejects invalid module markers without changing legacy simple boot" {
    prepare_cumulative_refresh
    cp "$WORK/base.status" "$db/status"
    extra_db="$bundles/extra/var/lib/dpkg"
    marker="$extra_db/.minios-cumulative-status"
    printf '%s' 'minios-cumulative-status 1' >"$marker"
    "$WORK/refresh" "$bundles" "$WORK/changes" simple
    [ ! -e "$db/lock" ]
    for contents in 'minios-cumulative-status 1' 'minios-cumulative-status 1\n\n' 'minios-cumulative-status 2\n'; do
        printf '%b' "$contents" >"$marker"
        run "$WORK/refresh" "$bundles" "$WORK/changes" merged
        [[ $status != 0 && $output == *'invalid cumulative status marker'* ]]
    done
    rm "$marker"
    ln -s "$WORK/marker" "$marker"
    run "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [[ $status != 0 && $output == *'invalid cumulative status marker'* ]]
    rm "$marker"
    cp "$WORK/marker" "$marker"
    mv "$extra_db" "$WORK/symlinked-db"
    ln -s "$WORK/symlinked-db" "$extra_db"
    run "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [[ $status != 0 && $output == *'invalid cumulative status marker'* ]]
    rm "$extra_db"
    mv "$WORK/symlinked-db" "$extra_db"
    rm "$extra_db/status"
    run "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [[ $status != 0 && $output == *'cumulative status marker without legacy status'* ]]
    cmp "$WORK/base.status" "$db/status"
    [ ! -e "$db/.minios-merge" ]
}

@test "dpkg reads legacy archless residuals alongside native and foreign package records" {
    prepare_refresh legacy
    native=$(dpkg --print-architecture)
    foreign=i386
    if [ "$native" = i386 ]; then foreign=amd64; fi
    printf '%s\n' "$native" "$foreign" >"$db/arch"
    mkdir "$db/updates"
    cat >"$bundles/core/var/lib/dpkg/status" <<STATUS
Package: sample
Status: hold ok not-installed

Package: sample
Status: install ok installed
Architecture: $native
Multi-Arch: same
Version: 1
Maintainer: Test <test@example.invalid>
Description: native module package

STATUS
    cat >"$bundles/extra/var/lib/dpkg/status" <<STATUS
Package: sample
Status: install ok not-installed
Architecture: $foreign

STATUS
    printf '/memory/bundles/extra=rr+wh\n/memory/bundles/core=rr+wh\n' >"$inventory"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [ "$(grep -cx 'Package: sample' "$db/status")" -eq 3 ]
    grep -qx 'Status: hold ok not-installed' "$db/status"
    selections=$(dpkg --admindir="$db" --get-selections 'sample*')
    grep -Eq "^sample:$native[[:space:]]+install$" <<<"$selections"
    grep -Eq "^sample:$foreign[[:space:]]+install$" <<<"$selections"
}

@test "modern refresh checks real lock ownership and reuses inherited OFDs" {
    prepare_refresh
    "$ROOT/build/minios-dpkg-state" split /dev/null "$WORK/base.status" "$bundles/core/var/lib/dpkg/status.d"
    printf '/memory/bundles/core=rr+wh\n' >"$inventory"
    cc -std=c11 -Wall -Wextra -o "$WORK/posix-lock" "$BATS_TEST_DIRNAME/dpkg-posix-lock.c"

    run "$WORK/posix-lock" "$db/lock" env MINIOS_DPKG_LOCKED=1 \
        "$WORK/refresh" "$bundles" "$WORK/changes" simple
    [[ $status != 0 && $output == *'dpkg database is busy: lock'* ]]
    [ ! -e "$db/status" ]
    run env MINIOS_DPKG_LOCKED=1 MINIOS_DPKG_FRONTEND_FD=999 MINIOS_DPKG_DB_FD=998 \
        "$WORK/refresh" --locked "$bundles" "$WORK/changes" simple
    [[ $status != 0 && $output == *'missing or invalid inherited dpkg lock'* ]]
    [ ! -e "$db/status" ]
    "$ROOT/build/minios-dpkg-state" locked "$WORK" "$WORK/refresh" "$bundles" "$WORK/changes" simple
    grep -qx 'Package: corepkg' "$db/status"
}

@test "mixed merged refresh refuses publication with only dpkg lock files created" {
    prepare_refresh
    cp "$WORK/base.status" "$bundles/core/var/lib/dpkg/status"
    "$ROOT/build/minios-dpkg-state" split /dev/null "$WORK/extra.status" "$bundles/extra/var/lib/dpkg/status.d"
    printf '/memory/bundles/extra=rr+wh\n/memory/bundles/core=rr+wh\n' >"$inventory"
    cp "$WORK/base.status" "$db/status"
    run "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [[ $status != 0 && $output == *'mixed legacy and format-1'* ]]
    cmp "$WORK/base.status" "$db/status"
    [ "$(ls -A "$db")" = $'lock\nlock-frontend\nstatus' ]
    [ ! -s "$db/lock" ] && [ ! -s "$db/lock-frontend" ]
}

@test "legacy statoverride reconciliation uses branch order and respects local changes" {
    prepare_refresh legacy
    cp "$WORK/base.status" "$bundles/core/var/lib/dpkg/status"
    cp "$WORK/extra.status" "$bundles/extra/var/lib/dpkg/status"
    printf '/memory/bundles/extra=rr+wh\n/memory/bundles/core=rr+wh\n' >"$inventory"
    printf '%s\n' 'root root 0644 /etc/with space' 'root root 0640 /etc/core' \
        'root root 0640 /etc/drop' >"$bundles/core/var/lib/dpkg/statoverride"
    printf '%s\n' 'root root 0600 /etc/with space' 'root root 0755 /etc/extra' \
        >"$bundles/extra/var/lib/dpkg/statoverride"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [ "$(grep -c ' /etc/with space$' "$db/statoverride")" -eq 1 ]
    grep -qx 'root root 600 /etc/with space' "$db/statoverride"
    grep -qx 'root root 640 /etc/core' "$db/statoverride"
    grep -qx 'root root 755 /etc/extra' "$db/statoverride"

    mkdir -p "$WORK/changes/var/lib/dpkg"
    dpkg-statoverride --admindir="$db" --remove /etc/drop
    dpkg-statoverride --admindir="$db" --remove '/etc/with space'
    dpkg-statoverride --admindir="$db" --add root root 0604 '/etc/with space'
    dpkg-statoverride --admindir="$db" --add root root 0700 /etc/local
    ln "$db/statoverride" "$WORK/changes/var/lib/dpkg/statoverride"
    printf '/memory/bundles/core=rr+wh\n' >"$inventory"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    grep -qx 'root root 604 /etc/with space' "$db/statoverride"
    grep -qx 'root root 700 /etc/local' "$db/statoverride"
    ! grep -q ' /etc/drop$' "$db/statoverride"
    ! grep -q ' /etc/extra$' "$db/statoverride"
}

@test "legacy statoverride preserves an old writable registry and rejects conflicting entries" {
    prepare_refresh legacy
    cp "$WORK/base.status" "$bundles/core/var/lib/dpkg/status"
    printf '/memory/bundles/core=rr+wh\n' >"$inventory"
    printf '%s\n' 'root root 0644 /etc/removed' >"$bundles/core/var/lib/dpkg/statoverride"
    mkdir -p "$WORK/changes/var/lib/dpkg"
    printf '%s\n' 'root root 0700 /etc/local' >"$db/statoverride"
    ln "$db/statoverride" "$WORK/changes/var/lib/dpkg/statoverride"
    "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [ "$(cat "$db/statoverride")" = 'root root 700 /etc/local' ]
    ln -f "$db/statoverride" "$WORK/changes/var/lib/dpkg/statoverride"
    printf '%s\n' 'root root 0600 /etc/local' >>"$db/statoverride"
    cp "$db/statoverride" "$WORK/before"
    run "$WORK/refresh" "$bundles" "$WORK/changes" merged
    [[ $status != 0 && $output == *'conflicting statoverride entries for /etc/local'* ]]
    cmp "$WORK/before" "$db/statoverride"
}

@test "refresh keeps boot and runtime branches, and recovers baseline without replaying status" {
    prepare_refresh
    "$ROOT/build/minios-dpkg-state" split /dev/null "$WORK/base.status" "$bundles/core/var/lib/dpkg/status.d"
    "$ROOT/build/minios-dpkg-state" split /dev/null "$WORK/extra.status" "$bundles/extra/var/lib/dpkg/status.d"
    printf '/memory/bundles/core=rr+wh\n' >"$inventory"
    mkdir "$db/updates"
    touch "$db/updates/0000"
    run "$WORK/refresh" "$bundles" "$WORK/changes" simple
    [[ $status != 0 && $output == *'Pending dpkg updates'* ]]
    rm "$db/updates/0000"
    mv "$WORK/usr/bin/minios-dpkg-state" "$WORK/state-tool"
    run "$WORK/refresh" "$bundles" "$WORK/changes" simple
    [[ $status != 0 && $output == *'format-1 modules require minios-dpkg-state'* ]]
    [ ! -e "$db/status" ]
    mv "$WORK/state-tool" "$WORK/usr/bin/minios-dpkg-state"
    printf '%s\n' 'root root 0644 /etc/unchanged' >"$db/statoverride"
    cp "$db/statoverride" "$WORK/unchanged"
    "$WORK/refresh" "$bundles" "$WORK/changes" simple
    cmp "$WORK/unchanged" "$db/statoverride"
    [ ! -e "$db/.minios-merge/statoverride.base" ]

    printf '%s=rr+wh\n/memory/bundles/core=rr+wh\n' "$bundles/extra" >"$inventory"
    mv() {
        if [[ ${!#} == */status.base ]]; then return 1; fi
        command mv "$@"
    }
    export -f mv
    run "$WORK/refresh" "$bundles" "$WORK/changes"
    [ "$status" -ne 0 ]
    unset -f mv
    grep -qx 'Package: corepkg' "$db/status"
    grep -qx 'Package: vlc-bin' "$db/status"
    cp "$db/status" "$WORK/published"
    printf 'Status: install ok installed\n' >"$WORK/malformed"
    cp "$WORK/malformed" "$db/status"
    run "$WORK/refresh" "$bundles" "$WORK/changes"
    [[ $status != 0 && $output == *'missing or empty Package field'* ]]
    cmp "$WORK/malformed" "$db/status"
    grep -qx 'Package: vlc-bin' "$db/.minios-merge/status.base"
    [ ! -e "$db/.minios-merge/pending" ]
    cp "$WORK/published" "$db/status"
    sed -i '/Package: vlc-bin/,$s/install ok installed/hold ok installed/' "$db/status"
    "$WORK/refresh" "$bundles" "$WORK/changes"
    grep -qx 'Status: hold ok installed' "$db/status"
    rm "$inventory"
    mkdir -p "$WORK/aufs/si_42"
    printf '%s=rw\n' "$WORK/changes" >"$WORK/aufs/si_42/br0"
    printf '%s=rr+wh\n' "$bundles/extra" >"$WORK/aufs/si_42/br1"
    printf '/memory/bundles/core=rr+wh\n' >"$WORK/aufs/si_42/br2"
    findmnt() { echo 'aufs rw,relatime,si=42'; }
    export -f findmnt
    "$WORK/refresh" "$bundles" "$WORK/changes"
    grep -qx 'Package: corepkg' "$db/status"
    grep -qx 'Version: 2.0' "$db/status"
    cp "$db/status" "$WORK/expected"
    echo '/memory/bundles/missing=rr+wh' >>"$inventory"
    run "$WORK/refresh" "$bundles" "$WORK/changes"
    [ "$status" -ne 0 ]
    cmp "$db/status" "$WORK/expected"
    rm "$db/status"
    run "$WORK/refresh" "$bundles" "$WORK/changes"
    [[ $status != 0 && $output == *'baseline exists without writable status'* ]]
}

@test "frontend and merger reject missing or malformed input before publishing" {
    run "$FRONTEND" --help
    [ "$status" -eq 0 ]
    run "$FRONTEND" "$WORK/missing-bundles"
    [ "$status" -ne 0 ]
    [[ "$output" == *'Bundles directory not found:'* ]]

    cat >"$WORK/malformed-current.status" <<'STATUS'
Status: install ok installed
Architecture: amd64
Version: 1.0

STATUS
    run "$MERGER" "$WORK/modules-old" "$WORK/malformed-current.status" \
        "$WORK/empty" "$WORK/info" "$WORK/rejected-current-base" \
        "$WORK/rejected-current-final"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Malformed status paragraph 1 in $WORK/malformed-current.status: missing or empty Package field"* ]]
    [ ! -e "$WORK/rejected-current-base" ]
    [ ! -e "$WORK/rejected-current-final" ]

    cat >"$WORK/malformed-module.status" <<'STATUS'
Package: broken-module-package
Status: install ok installed
Architecture: amd64

STATUS
    run "$MERGER" "$WORK/malformed-module.status" "$WORK/empty" \
        "$WORK/empty" "$WORK/info" "$WORK/rejected-module-base" \
        "$WORK/rejected-module-final"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Malformed status paragraph 1 in $WORK/malformed-module.status: missing or empty Version field"* ]]
    [ ! -e "$WORK/rejected-module-base" ]
    [ ! -e "$WORK/rejected-module-final" ]
}

prepare_removed_modules() {
    "$MERGER" "$WORK/modules-old" "$WORK/empty" "$WORK/empty" \
        "$WORK/info" "$WORK/base-old" "$WORK/final-old"
    "$MERGER" "$WORK/base.status" "$WORK/final-old" "$WORK/base-old" \
        "$WORK/info" "$WORK/base-new" "$WORK/final-new"
}

@test "removed modules disappear and shared package versions roll back" {
    prepare_removed_modules
    grep -q '^Package: vlc-bin$' "$WORK/final-old"
    grep -A3 '^Package: shared$' "$WORK/final-old" | grep -q 'Version: 2.0'
    ! grep -q '^Package: vlc-bin$' "$WORK/final-new"
    grep -A3 '^Package: shared$' "$WORK/final-new" | grep -q 'Version: 1.0'
}

@test "writable installs survive later refresh; stale synthetic packages do not" {
    prepare_removed_modules
    cp "$WORK/final-new" "$WORK/current-local"
    cat >>"$WORK/current-local" <<'STATUS'
Package: localpkg
Status: install ok installed
Architecture: amd64
Version: 9.0

STATUS
    touch "$WORK/info/localpkg.list"
    "$MERGER" "$WORK/base.status" "$WORK/current-local" "$WORK/base-new" \
        "$WORK/info" "$WORK/base-next" "$WORK/final-local"
    grep -q '^Package: localpkg$' "$WORK/final-local"
    rm -f "$WORK/info/localpkg.list"
    "$MERGER" "$WORK/base.status" "$WORK/current-local" "$WORK/base-new" \
        "$WORK/info" "$WORK/base-stale" "$WORK/final-stale"
    ! grep -q '^Package: localpkg$' "$WORK/final-stale"

    sed '0,/Status: install ok installed/s//Status: hold ok installed/' \
        "$WORK/base.status" >"$WORK/current-baseline-hold"
    "$MERGER" "$WORK/base.status" "$WORK/current-baseline-hold" \
        "$WORK/base-new" "$WORK/info" "$WORK/base-baseline-hold" \
        "$WORK/final-baseline-hold"
    grep -A2 '^Package: corepkg$' "$WORK/final-baseline-hold" | grep -q 'Status: hold ok installed'
}

@test "migration removes self-fed module entries but preserves genuine local state" {
    "$MERGER" "$WORK/modules-old" "$WORK/empty" "$WORK/empty" \
        "$WORK/info" "$WORK/base-old" "$WORK/final-old"
    "$MERGER" "$WORK/base.status" "$WORK/final-old" /dev/null \
        "$WORK/info" "$WORK/base-migrate" "$WORK/final-migrate"
    ! grep -q '^Package: vlc-bin$' "$WORK/final-migrate"
    grep -A3 '^Package: shared$' "$WORK/final-migrate" | grep -q 'Version: 1.0'

    touch "$WORK/info/localpkg.list"
    cp "$WORK/final-old" "$WORK/current-migrate-local"
    cat >>"$WORK/current-migrate-local" <<'STATUS'
Package: localpkg
Status: install ok installed
Architecture: amd64
Version: 9.0

STATUS
    "$MERGER" "$WORK/base.status" "$WORK/current-migrate-local" \
        /dev/null "$WORK/info" "$WORK/base-migrate2" "$WORK/final-migrate2"
    grep -q '^Package: localpkg$' "$WORK/final-migrate2"
    ! grep -q '^Package: vlc-bin$' "$WORK/final-migrate2"

    rm -f "$WORK/info/localpkg.list"
    sed '0,/Status: install ok installed/s//Status: hold ok installed/' \
        "$WORK/base.status" >"$WORK/current-hold"
    "$MERGER" "$WORK/base.status" "$WORK/current-hold" /dev/null \
        "$WORK/info" "$WORK/base-hold" "$WORK/final-hold"
    grep -A2 '^Package: corepkg$' "$WORK/final-hold" | grep -q 'Status: hold ok installed'
}
