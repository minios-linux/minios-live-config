#!/bin/sh

# Library of shell functions to help write live-config components

pkg_is_installed() {
    local package="$1"
    if [ -z "$package" ]; then
        echo "ERROR: pkg_is_installed() needs a package as parameter" >&2
        exit 1
    fi
    if dpkg-query -f'${db:Status-Status}\n' -W $package 2>/dev/null | grep -q ^installed; then
        return 0
    fi
    return 1
}

pkg_test_version() {
    local package="$1"
    local relation="$2"
    local version="$3"
    if [ -z "$package" ] || [ -z "$relation" ] || [ -z "$version" ]; then
        echo "ERROR: pkg_test_version() takes three arguments: <package>, <relation>, <version>" >&2
        exit 1
    fi
    local instver=$(dpkg-query -f'${Version}\n' -W $package 2>/dev/null)
    if [ -z "$instver" ]; then
        echo "ERROR: can't test version of package $package if it's not installed"
        exit 1
    fi
    if dpkg --compare-versions "$instver" "$relation" "$version"; then
        return 0
    fi
    return 1
}

component_was_executed() {
    local component="$1"
    if [ -z "$component" ]; then
        echo "ERROR: component_was_executed() needs a component as parameter" >&2
        exit 1
    fi
    if test -e /var/lib/live/config/$component; then
        return 0
    fi
    return 1
}

is_virtual() {
    local VM_TYPE="$1"
    if [ -z "$VM_TYPE" ]; then
        if grep -qEi "(VirtualBox|VMware|KVM|QEMU|Xen|microsoft corporation|Bochs)" /sys/class/dmi/id/product_name 2>/dev/null || grep -qEi "(Oracle|microsoft corporation|Bochs)" /sys/class/dmi/id/sys_vendor 2>/dev/null; then
            return 0
        else
            return 1
        fi
    else
        case "$VM_TYPE" in
        VirtualBox)
            if grep -qEi "VirtualBox" /sys/class/dmi/id/product_name 2>/dev/null || grep -qEi "Oracle" /sys/class/dmi/id/sys_vendor 2>/dev/null; then
                return 0
            fi
            ;;
        VMware)
            if grep -qEi "VMware" /sys/class/dmi/id/product_name 2>/dev/null; then
                return 0
            fi
            ;;
        KVM | QEMU)
            if grep -qEi "(KVM|QEMU)" /sys/class/dmi/id/product_name 2>/dev/null || grep -qEi "Bochs" /sys/class/dmi/id/sys_vendor 2>/dev/null; then
                return 0
            fi
            ;;
        Xen)
            if grep -qEi "Xen" /sys/class/dmi/id/product_name 2>/dev/null; then
                return 0
            fi
            ;;
        Hyper-V)
            if grep -qEi "microsoft corporation" /sys/class/dmi/id/sys_vendor 2>/dev/null && grep -qEi "virtual machine" /sys/class/dmi/id/product_name 2>/dev/null; then
                return 0
            fi
            ;;
        *)
            echo "Usage: is_virtual [VirtualBox|VMware|KVM|QEMU|Xen|Hyper-V]" >&2
            return 1
            ;;
        esac
        return 1
    fi
}

get_device() {
    DEVICE=$(df "$1" | awk 'NR==2 {print $1}')
    echo "${DEVICE}"
}

get_device_name() {
    DEVICE_NAME=$(df "$1" | awk 'NR==2 {print $1}' | awk -F/ '{print $NF}')
    echo "${DEVICE_NAME}"
}

get_filesystem_type() {
    DEVICE=$(df "$1" | awk 'NR==2 {print $1}')
    FS_TYPE=$(blkid -o value -s TYPE "${DEVICE}")
    echo "${FS_TYPE}"
}

get_mount_point() {
    MOUNT_POINT=$(df "$1" | awk 'NR==2 {print $6}')
    echo "${MOUNT_POINT}"
}

get_live_medium_path() {
    # Returns the path to live medium directory
    if [ -d "/lib/live/mount/medium" ]; then
        echo "/lib/live/mount/medium"
    elif [ -d "/run/initramfs/memory/data" ]; then
        echo "/run/initramfs/memory/data"
    else
        echo ""
    fi
}

# Return the selected content directory, not the mount containing it.
# Only absence permits legacy discovery. An invalid marker must not redirect
# a read or write to a different installation.
get_live_data_path() {
    local record
    if [ -x /usr/bin/minios-data-path ]; then
        /usr/bin/minios-data-path
        return
    fi

    # With an older minios-tools package, only use default legacy paths when
    # there is no boot selection to interpret. A broken record still counts.
    for record in /run/initramfs/minios-data-path /run/initramfs/var/log/from.log \
        /run/initramfs/log/from.log /run/initramfs/memory/toram; do
        if [ -e "$record" ] || [ -L "$record" ]; then
            return 2
        fi
    done
    return 1
}

seed_live_config() {
    local data source target=/etc/live/config.conf
    [ ! -e "$target" ] && [ ! -L "$target" ] || return 0

    if data=$(get_live_data_path); then
        source=$data/config.conf
    elif [ "$?" -eq 1 ]; then
        for source in /lib/live/mount/medium/minios/config.conf /run/initramfs/memory/data/minios/config.conf; do
            [ ! -f "$source" ] || break
        done
    else
        return 0
    fi

    [ ! -f "$source" ] || cp -fp "$source" "$target"
}

apply_live_config_files() {
    local action="$1" directory="$2" file found=false
    for file in "$directory"/*; do
        [ -f "$file" ] || continue
        found=true
        "$action" "file://$file"
    done
    [ "$found" = true ]
}

get_live_bundles_path() {
    # Returns the path to bundles directory
    if [ -d "/lib/live/mount/bundles" ]; then
        echo "/lib/live/mount/bundles"
    elif [ -d "/run/initramfs/memory/bundles" ]; then
        echo "/run/initramfs/memory/bundles"
    else
        echo ""
    fi
}

get_live_changes_path() {
    # Returns the path to changes directory
    if [ -d "/lib/live/mount/changes" ]; then
        echo "/lib/live/mount/changes"
    elif [ -d "/run/initramfs/memory/changes" ]; then
        echo "/run/initramfs/memory/changes"
    else
        echo ""
    fi
}

# The live-config process exports the resolved setting to its children. Tools
# invoked later can still use the files from which live-config reads it.
minios_debug_enabled() {
    (
    local debug=${LIVE_CONFIG_DEBUG:-} token file
    if [ -z "$debug" ]; then
        for file in /etc/live/config.conf /etc/live/config.conf.d/*.conf; do
            [ -f "$file" ] || continue
            # Configuration files are shell files throughout live-config.
            . "$file"
            debug=${LIVE_CONFIG_DEBUG:-}
        done
    fi
    for token in ${LIVE_CONFIG_CMDLINE:-} $(cat "${MINIOS_DEBUG_CMDLINE_FILE:-/proc/cmdline}" 2>/dev/null); do
        case "$token" in
            live-config.debug|debug) debug=true ;;
            live-config.debug=false|debug=false) debug=false ;;
        esac
    done
    [ "$debug" = true ]
    )
}
