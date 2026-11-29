#!/usr/bin/env bats

setup() {
    ROOT=$(CDPATH= cd -- "$BATS_TEST_DIRNAME/.." && pwd)
    tree=$(mktemp -d "${TMPDIR:-/tmp}/minios-live-data-test.XXXXXX")
    runtime="$tree/run/initramfs"
    default="$runtime/memory/data/minios"
    legacy="$tree/lib/live/mount/medium/minios"
    selected="$runtime/memory/data/systems/System A"
    mkdir -p "$default" "$selected" "$tree/usr/bin" "$tree/etc/live" \
        "$tree/root" "$tree/var/lib/live/config"

    runtime_fixture "$ROOT/frontend/config.sh" >"$tree/config.sh"
    for component in 0010-debconf 0044-user-ssh-keys 9990-hooks; do
        sed -e '\|^\. /usr/lib/live/config.sh$|d' \
            -e '\|^\. /lib/live/setup-network.sh$|d' -e '/^Cmdline$/,$d' \
            "$ROOT/components/$component" | runtime_fixture >"$tree/$component"
    done

    export TEST_SELECTED="$selected" TEST_RESOLVER_STATUS=0
    cat >"$tree/usr/bin/minios-data-path" <<'SH'
#!/bin/sh
[ "$TEST_RESOLVER_STATUS" -eq 0 ] || exit "$TEST_RESOLVER_STATUS"
printf '%s\n' "$TEST_SELECTED"
SH
    chmod +x "$tree/usr/bin/minios-data-path"
}

teardown() {
    [ -z "${tree:-}" ] || rm -rf -- "$tree"
}

runtime_fixture() {
    sed -e "s|/run/initramfs|$tree/run/initramfs|g" \
        -e "s|/lib/live/mount|$tree/lib/live/mount|g" \
        -e "s|/usr/bin/minios-data-path|$tree/usr/bin/minios-data-path|g" \
        -e "s|/usr/lib/live/config-hooks|$tree/usr/lib/live/config-hooks|g" \
        -e "s|/usr/lib/live/config-preseed|$tree/usr/lib/live/config-preseed|g" \
        -e "s|/etc/live/config.conf|$tree/etc/live/config.conf|g" \
        -e "s|/var/lib/live/config|$tree/var/lib/live/config|g" \
        -e "s|\"/root\"|\"$tree/root\"|g" "$@"
}

@test "config seeding uses selected content regardless of default or legacy decoys" {
    mkdir -p "$legacy" "$runtime/memory/iso/minios" "$runtime/memory/toram"
    printf 'default\n' >"$default/config.conf"
    printf 'legacy\n' >"$legacy/config.conf"
    for selected_path in "$selected" "$runtime/memory/iso/minios" "$runtime/memory/toram"; do
        printf 'selected\n' >"$selected_path/config.conf"
        TEST_SELECTED="$selected_path" sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
        [ "$(cat "$tree/etc/live/config.conf")" = selected ]
        rm "$tree/etc/live/config.conf"
    done
}

@test "config seeding never replaces local config or falls back on missing selected config" {
    printf 'default\n' >"$default/config.conf"
    sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
    [ ! -e "$tree/etc/live/config.conf" ]
    TEST_RESOLVER_STATUS=2 sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
    [ ! -e "$tree/etc/live/config.conf" ]
    printf 'local\n' >"$tree/etc/live/config.conf"
    printf 'selected\n' >"$selected/config.conf"
    sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
    [ "$(cat "$tree/etc/live/config.conf")" = local ]
}

@test "only marker absence permits fallback and preserves legacy config precedence" {
    mkdir -p "$legacy"
    printf 'default\n' >"$default/config.conf"
    printf 'legacy\n' >"$legacy/config.conf"
    TEST_RESOLVER_STATUS=1 sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
    [ "$(cat "$tree/etc/live/config.conf")" = legacy ]

    rm "$tree/etc/live/config.conf" "$tree/usr/bin/minios-data-path" "$legacy/config.conf"
    sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
    [ "$(cat "$tree/etc/live/config.conf")" = default ]
}

@test "without the shared resolver, new or old boot records block sibling fallback" {
    printf 'default\n' >"$default/config.conf"
    rm "$tree/usr/bin/minios-data-path"
    mkdir -p "$runtime/var/log" "$runtime/log"
    for record in "$runtime/minios-data-path" "$runtime/var/log/from.log" "$runtime/log/from.log"; do
        printf 'systems/Other\n' >"$record"
        run sh -c '. "$1"; get_live_data_path' sh "$tree/config.sh"
        [ "$status" -eq 2 ]
        sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
        [ ! -e "$tree/etc/live/config.conf" ]
        rm "$record"
    done
    ln -s missing "$runtime/minios-data-path"
    sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
    [ ! -e "$tree/etc/live/config.conf" ]
    rm "$runtime/minios-data-path"
    mkdir "$runtime/memory/toram"
    sh -c '. "$1"; seed_live_config' sh "$tree/config.sh"
    [ ! -e "$tree/etc/live/config.conf" ]
}

@test "both init backends seed from the same selected content" {
    printf 'selected\n' >"$selected/config.conf"
    printf 'default\n' >"$default/config.conf"
    cat >"$tree/usr/bin/live-config" <<'SH'
#!/bin/sh
exit 0
SH
    chmod +x "$tree/usr/bin/live-config"
    sed -e "s|/usr/lib/live/config.sh|$tree/config.sh|g" \
        -e "s|/usr/bin/live-config|$tree/usr/bin/live-config|g" \
        -e 's/^[[:space:]]*sync$/:/' "$ROOT/backend/sysvinit/live-config.init" >"$tree/init"
    sh "$tree/init" start
    [ "$(cat "$tree/etc/live/config.conf")" = selected ]

    rm "$tree/etc/live/config.conf"
    start_pre=$(sed -n "s|^ExecStartPre=/bin/sh -c \"\\(.*\\); sync\"\$|\\1|p" \
        "$ROOT/backend/systemd/live-config.systemd" |
        sed "s|/usr/lib/live/config.sh|$tree/config.sh|g")
    sh -c "$start_pre"
    [ "$(cat "$tree/etc/live/config.conf")" = selected ]
}

write_hook() {
    printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$2" >"$1"
}

@test "medium hooks use the selected directory without changing explicit or filesystem hook order" {
    mkdir -p "$selected/config-hooks" "$default/config-hooks" "$tree/usr/lib/live/config-hooks"
    write_hook "$selected/config-hooks/01 selected" selected
    write_hook "$default/config-hooks/01-default" default
    write_hook "$tree/usr/lib/live/config-hooks/01-filesystem" filesystem
    write_hook "$tree/explicit" explicit
    export LIVE_HOOKS="file://$tree/explicit|medium|filesystem"

    run sh -c '. "$1"; . "$2"; Config' sh "$tree/config.sh" "$tree/9990-hooks"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'explicit\nselected\nfilesystem')" ]

    rm "$selected/config-hooks/01 selected"
    run sh -c '. "$1"; . "$2"; Config' sh "$tree/config.sh" "$tree/9990-hooks"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'explicit\nfilesystem')" ]

    export TEST_RESOLVER_STATUS=1
    run sh -c '. "$1"; . "$2"; Config' sh "$tree/config.sh" "$tree/9990-hooks"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'explicit\ndefault\nfilesystem')" ]

    export LIVE_HOOKS=medium TEST_RESOLVER_STATUS=0
    run sh -c '. "$1"; . "$2"; Config' sh "$tree/config.sh" "$tree/9990-hooks"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "medium preseed uses the selected directory without changing explicit or filesystem order" {
    mkdir -p "$selected/config-preseed" "$default/config-preseed" "$tree/usr/lib/live/config-preseed"
    printf 'selected\n' >"$selected/config-preseed/01 selected"
    printf 'default\n' >"$default/config-preseed/01-default"
    printf 'filesystem\n' >"$tree/usr/lib/live/config-preseed/01-filesystem"
    printf 'explicit\n' >"$tree/explicit"
    printf '#!/bin/sh\ncat\n' >"$tree/usr/bin/debconf-set-selections"
    chmod +x "$tree/usr/bin/debconf-set-selections"
    export LIVE_DEBCONF_PRESEED="filesystem|medium|file://$tree/explicit" PATH="$tree/usr/bin:$PATH"

    run sh -c '. "$1"; . "$2"; Config' sh "$tree/config.sh" "$tree/0010-debconf"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'filesystem\nselected\nexplicit')" ]

    export TEST_RESOLVER_STATUS=2
    run sh -c '. "$1"; . "$2"; Config' sh "$tree/config.sh" "$tree/0010-debconf"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'filesystem\nexplicit')" ]
}

sync_keys() {
    sh -c '
        . "$1"; . "$2"
        id() { [ "$1" = root ]; }
        chown() { :; }
        Cmdline
        Config
    ' sh "$tree/config.sh" "$tree/0044-user-ssh-keys"
}

@test "SSH keys come from selected content and toram prevents reverse sync" {
    printf 'selected\n' >"$selected/authorized_keys.root"
    printf 'default\n' >"$default/authorized_keys.root"
    export LIVE_CONFIG_CMDLINE='boot=live from=/dev/disk/by-label/USB/systems/A toram=full'
    run sync_keys
    [ "$status" -eq 0 ]
    [ "$(cat "$tree/root/.ssh/authorized_keys")" = selected ]

    printf 'new local\n' >"$tree/root/.ssh/authorized_keys"
    touch -t 200001010000 "$selected/authorized_keys.root"
    run sync_keys
    [ "$status" -eq 0 ]
    [ "$(cat "$selected/authorized_keys.root")" = selected ]
    [ "$(cat "$default/authorized_keys.root")" = default ]
}

@test "SSH uses the resolved ISO but skips invalid and unverified sources" {
    mkdir -p "$runtime/var/log" "$runtime/memory/iso/minios" "$tree/unrelated"
    touch "$runtime/memory/iso/minios/01.sb" "$default/01.sb" "$tree/unrelated/01.sb"
    printf 'ISO\n' >"$runtime/memory/iso/minios/authorized_keys.root"
    printf 'default\n' >"$default/authorized_keys.root"
    printf 'unrelated\n' >"$tree/unrelated/authorized_keys.root"
    printf '../iso/minios\n' >"$runtime/var/log/from.log"
    export LIVE_CONFIG_CMDLINE='boot=live from=disk.iso'
    export TEST_RESOLVER_STATUS=2
    run sync_keys
    [ "$status" -eq 0 ]
    [ ! -e "$tree/root/.ssh/authorized_keys" ]

    export TEST_RESOLVER_STATUS=0 TEST_SELECTED="$runtime/memory/iso/minios"
    run sync_keys
    [ "$status" -eq 0 ]
    [ "$(cat "$tree/root/.ssh/authorized_keys")" = ISO ]

    rm "$tree/root/.ssh/authorized_keys" "$runtime/var/log/from.log"
    export TEST_RESOLVER_STATUS=1
    export LIVE_CONFIG_CMDLINE="boot=live from=$tree/unrelated"
    run sync_keys
    [ "$status" -eq 0 ]
    [ ! -e "$tree/root/.ssh/authorized_keys" ]

    explicit="$runtime/memory/data/systems/explicit"
    mkdir -p "$explicit"
    touch "$explicit/01.sb"
    printf 'explicit\n' >"$explicit/authorized_keys.root"
    export LIVE_CONFIG_CMDLINE='boot=live from=/systems/explicit'
    run sync_keys
    [ "$status" -eq 0 ]
    [ "$(cat "$tree/root/.ssh/authorized_keys")" = explicit ]
}
