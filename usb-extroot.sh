#!/bin/sh
# usb-extroot.sh - fully automatic OpenWrt extroot on a USB drive
#
# Copyright (C) 2026 Armin KarimZadeh
# Written from scratch, following the official OpenWrt extroot guide:
#   https://openwrt.org/docs/guide-user/additional-software/extroot_configuration
#
# WARNING: the USB disk is ERASED without asking. The router reboots at the end.
# Usage: sh usb-extroot.sh [/dev/sdX]   (default: first /dev/sd? found)

set -eu

DISK="${1:-}"
STAGING="/tmp/extroot_stage"
PACKAGES="block-mount kmod-fs-ext4 e2fsprogs parted \
kmod-usb-storage kmod-usb-storage-uas usbutils"

info() { printf '\n[*] %s\n\n' "$*"; }
die()  { printf '[!] %s\n' "$*" >&2; exit 1; }

cleanup() {
    grep -q " $STAGING " /proc/mounts 2>/dev/null && umount "$STAGING" 2>/dev/null || true
}
trap cleanup EXIT

check_environment() {
    [ "$(id -u)" -eq 0 ] || die "Run as root."
    [ -f /etc/openwrt_release ] || die "This is not OpenWrt."
}

find_disk() {
    # USB drivers are installed first, so wait for the disk to show up
    n=0
    while :; do
        if [ -z "$DISK" ]; then
            for candidate in /dev/sd?; do
                [ -b "$candidate" ] && DISK="$candidate" && break
            done
        fi
        [ -n "$DISK" ] && [ -b "$DISK" ] && break
        n=$((n + 1))
        [ "$n" -le 20 ] || die "No USB disk found. Plug one in."
        sleep 1
    done

    if grep -E "^${DISK}[p0-9]* /overlay " /proc/mounts >/dev/null; then
        die "Extroot is already active on $DISK."
    fi
}

part_name() {
    case "$DISK" in
        *[0-9]) echo "${DISK}p1" ;;
        *)      echo "${DISK}1" ;;
    esac
}

install_packages() {
    info "Installing packages..."
    opkg update || die "opkg update failed. Is the router online?"
    # shellcheck disable=SC2086
    opkg install $PACKAGES || die "Package installation failed."
}

release_disk() {
    grep "^${DISK}" /proc/mounts | cut -d' ' -f1 | while read -r dev; do
        umount "$dev" || die "Cannot unmount $dev"
    done
}

make_partition() {
    PART="$(part_name)"
    info "Partitioning $DISK..."
    parted -s "$DISK" -- mklabel gpt mkpart extroot ext4 1MiB 100% \
        || die "parted failed."

    n=0
    until [ -b "$PART" ]; do
        n=$((n + 1))
        [ "$n" -le 15 ] || die "$PART never appeared."
        sleep 1
    done

    info "Formatting $PART..."
    mkfs.ext4 -F -L extroot "$PART" >/dev/null || die "mkfs.ext4 failed."
}

write_fstab() {
    ORIG_OVERLAY="$(awk '$2 == "/overlay" { print $1; exit }' /proc/mounts)"
    [ -n "$ORIG_OVERLAY" ] || die "Cannot detect the current overlay device."

    PART_UUID="$(block info "$PART" | sed -n 's/.*UUID="\([^"]*\)".*/\1/p')"
    [ -n "$PART_UUID" ] || die "Cannot read UUID of $PART."

    info "Updating fstab..."
    uci -q delete fstab.rwm || true
    uci set fstab.rwm=mount
    uci set fstab.rwm.device="$ORIG_OVERLAY"
    uci set fstab.rwm.target="/rwm"

    uci -q delete fstab.extroot || true
    uci set fstab.extroot=mount
    uci set fstab.extroot.uuid="$PART_UUID"
    uci set fstab.extroot.target="/overlay"
    uci set fstab.extroot.enabled="1"
    uci commit fstab
}

migrate_overlay() {
    info "Copying overlay to USB..."
    mkdir -p "$STAGING"
    mount "$PART" "$STAGING" || die "Cannot mount $PART."
    tar -C /overlay -cf - . | tar -C "$STAGING" -xf - || die "Copy failed."
    sync
    umount "$STAGING"
}

main() {
    check_environment
    install_packages
    find_disk
    release_disk
    make_partition
    write_fstab
    migrate_overlay
    info "Done. Rebooting in 5 seconds..."
    sleep 5
    reboot
}

main
