#!/usr/bin/env bats

setup() {
    local root="$BATS_TEST_DIRNAME/.."
    work=$(mktemp -d)
    export work
    mkdir -p "$work/sbin" "$work/bundles" "$work/changes"
    mkfifo "$work/release" "$work/finished"
    sed -e "s|/usr/lib/live/config.sh|$work/config.sh|g" \
        -e "s|/usr/sbin/|$work/sbin/|g" \
        -e "s|/var/log/minios|$work/log|g" \
        "$root/components/1220-config-module-mode" >"$work/component"
    cat >"$work/config.sh" <<'SH'
get_live_bundles_path() { echo "$work/bundles"; }
get_live_changes_path() { echo "$work/changes"; }
SH
    cat >"$work/sbin/minios-update-cache" <<'SH'
#!/bin/sh
echo "Refreshing $1 ($MINIOS_CACHE_GROUPS)"
read -r signal <"$work/release"
echo finished >"$work/finished"
SH
    chmod +x "$work/sbin/minios-update-cache"
}

teardown() {
    rm -rf -- "$work"
}

@test "merged boots launch the cache refresh again without waiting for it" {
    export LIVE_CONFIG_CMDLINE=module-mode=merged
    export MINIOS_CACHE_GROUPS=icons
    for boot in 1 2; do
        # A synchronous invocation would wait for the FIFO and time out.
        timeout 5 sh "$work/component"
        timeout 5 sh -c 'echo go >"$work/release"; cat "$work/finished"'
        grep -Fx "Refreshing $work/bundles (all)" "$work/log/minios-update-cache.output.log"
    done
}

@test "simple boot does not start the cache refresh" {
    LIVE_CONFIG_CMDLINE=module-mode=simple timeout 5 sh "$work/component"
    [ ! -e "$work/log/minios-update-cache.output.log" ]
}
