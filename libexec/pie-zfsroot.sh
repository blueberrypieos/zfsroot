# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 The Blueberry Pie OS Authors
#
# pie-zfsroot.sh: shell functions for the ZFS root commands, sourced by
# them from /usr/libexec.

PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

ADMIN=/usr/lib/blueberry-pie-os/dpkg
UPDATE=/System/Volumes/Update
TARGET=/var/run/pie-softreboot
LOCK=/var/run/pie-zfsroot.lock
DATA_PATHS="/private/var /private/tmp /Users /Volumes /cores /usr/local"

die() {
	echo "${0##*/}: $*" >&2
	exit 1
}

need_root() {
	[ "$(id -u)" = 0 ] || die "must be run as root"
}

serialize() {
	if [ -z "${PIE_ZFSROOT_LOCKED:-}" ]; then
		PIE_ZFSROOT_LOCKED=1
		export PIE_ZFSROOT_LOCKED
		exec lockf -k "$LOCK" "$@"
	fi
}

exclusive() {
	serialize "$@"
	if [ -z "${PIE_ZFSROOT_DPKG:-}" ]; then
		PIE_ZFSROOT_DPKG=1
		export PIE_ZFSROOT_DPKG
		set -- -- "$@"
		[ -d "$UPDATE$ADMIN" ] && set -- "$UPDATE$ADMIN" "$@"
		exec /usr/libexec/pie-dpkg-lock "$ADMIN" "$@"
	fi
}

root_ds() {
	mount | awk '$2 == "on" && $3 == "/" && $4 == "(zfs," { print $1; exit }'
}

prop() {
	zfs get -H -o value "$1" "$2" 2>/dev/null
}

pprop() {
	v=$(zpool get -H -o value "$1" "$2" 2>/dev/null) || return 1
	[ "$v" = - ] && v=
	echo "$v"
}

exists() {
	zfs list -H -o name "$1" > /dev/null 2>&1
}

sealed() {
	[ "$(prop pie:sealed "$1")" = on ]
}

stamp() {
	date -u +%Y%m%dT%H%M%SZ
}

snapname() {
	b=$(bootid)
	echo "$1-$(stamp)${b:+-$b}"
}

rootset() {
	if [ "$(prop pie:dirty "$1")" = on ]; then
		echo dirty
	else
		prop pie:kernelset "$1"
	fi
}

record() {
	zfs set pie:kernelset="$2" "$1" && zfs inherit pie:dirty "$1"
}

changing() {
	g=$(prop guid "$1") && b=$(bootid) && t=$(stamp) || return 1
	case $g in ""|-|*[!0-9]*) return 1 ;; esac
	[ -n "$b" ] && [ -n "$t" ] || return 1
	echo "changing-$g-$b-$$-$t"
}

next_root() {
	n=$(zfs list -H -o name -d 1 -t filesystem "$1/root" 2>/dev/null |
		sed -n "s|^$1/root/\([0-9][0-9]*\)$|\1|p" | sort -n | tail -n 1)
	echo "$1/root/$(( ${n:-0} + 1 ))"
}

kernelset() {
	(
		cd "$1" && [ -d usr/lib/blueberry-pie-os/boot ] && [ -d System/Library/Extensions ] || exit 1
		dirs="usr/lib/blueberry-pie-os/boot System/Library/Extensions"
		[ -d Library/Extensions ] && dirs="$dirs Library/Extensions"
		[ -d usr/lib/blueberry-pie-os/kexts.early ] && dirs="$dirs usr/lib/blueberry-pie-os/kexts.early"
		files=$(find $dirs -type f) || exit 1
		[ -n "$files" ] || exit 1
		sums=$(find $dirs -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) || exit 1
		[ -n "$sums" ] || exit 1
		h=$(echo "$sums" | sha256sum) || exit 1
		h=${h%% *}
		[ ${#h} = 64 ] || exit 1
		echo "$h"
	)
}

zfs_config() {
	for f in dpkg.cfg:etc/dpkg/dpkg.cfg.d/pie-zfs apt.conf:etc/apt/apt.conf.d/40pie-zfs; do
		src=$1/usr/lib/blueberry-pie-os/zfs/${f%%:*} dst=$1/${f#*:}
		[ -f "$src" ] || continue
		cmp -s "$src" "$dst" && continue
		mkdir -p "${dst%/*}" && cp "$src" "$dst.new" && mv -f "$dst.new" "$dst" || return 1
	done
}

db_link() {
	l=$1/private/var/lib/dpkg t=../../../usr/lib/blueberry-pie-os/dpkg
	[ -L "$l" ] && [ "$(readlink "$l")" = "$t" ] && return 0
	if [ -L "$l" ]; then
		rm "$l" || return 1
	elif [ -d "$l" ]; then
		rmdir "$l" 2>/dev/null || return 1
	fi
	[ ! -e "$l" ] && mkdir -p "$1/private/var/lib" && ln -s "$t" "$l"
}

bootid() {
	sysctl -n kern.bootsessionuuid 2>/dev/null
}

valid() {
	[ ${#1} = 64 ] && case $1 in *[!0-9a-f]*) false ;; esac
}

coldkernel() {
	bt=$(bootid)
	[ -n "$bt" ] && [ "$(pprop pie:coldboot "$1")" = "$bt" ] || return 0
	k=$(pprop pie:coldkernel "$1")
	! valid "$k" || echo "$k"
}

trial_boot() {
	sysctl -n kern.bootargs 2>/dev/null | awk '{ for (i=1;i<=NF;i++) if ($i == "pie_trial=1") found=1 } END { exit !found }'
}

trial_pending() {
	[ -n "$(pprop pie:trialroot "$1")" ] || [ -n "$(pprop pie:trialrecoverysnapshot "$1")" ]
}

boot_from() {
	! trial_boot || { echo "${0##*/}: protected trials do not update persistent boot files" >&2; return 1; }
	zpool set pie:bootkernel=pending "$1" &&
		/usr/libexec/blueberry-pie-os-update-boot --from "$2/usr/lib/blueberry-pie-os/boot" &&
		zpool set pie:bootkernel="$3" "$1"
}

mount_at() {
	mkdir -p "$2" 2>/dev/null
	if [ "${3:-}" = ro ]; then
		/usr/libexec/pie-mount -r "$1" "$2"
	else
		/usr/libexec/pie-mount "$1" "$2"
	fi
}

mount_data() {
	list=$(zfs list -H -o name,mountpoint -r -t filesystem "$1" 2>/dev/null) || return 1
	[ -n "$list" ] || return 1
	if ! echo "$list" | awk -v d="$1" 'NR == 1 { exit !($1 == d && $2 == "/private/var") }'; then
		echo "${0##*/}: $1's mountpoint is not /private/var" >&2
		return 1
	fi
	echo "$list" | while read -r ds mp; do
		case $mp in
		/*) mount_at "$ds" "$2$mp" || exit 1 ;;
		esac
	done
}

make_root() {
	zfs clone -o mountpoint=legacy -o canmount=noauto -o readonly=off \
		-o pie:sealed="$3" -o pie:parent="${1%@*}" "$1" "$2" || return 1
	root_tmp=$(mktemp -d /private/var/tmp/pie-root.XXXXXX) || { zfs destroy "$2"; return 1; }
	if mount_at "$2" "$root_tmp" ro; then
		ks=$(kernelset "$root_tmp")
		umount "$root_tmp"
	else
		ks=
	fi
	rmdir "$root_tmp" && root_tmp=
	if [ -z "$ks" ] || ! zfs set pie:kernelset="$ks" "$2"; then
		zfs destroy "$2"
		return 1
	fi
}
