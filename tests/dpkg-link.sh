#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 The Blueberry Pie OS Authors
# usage: sh tests/dpkg-link.sh [SOURCE]
set -eu
LC_ALL=C
export LC_ALL
source=${1:-$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)}
source=$(CDPATH= cd -- "$source" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/pie-dpkg-link.XXXXXX")
trap 'rm -rf "$work"' EXIT HUP INT TERM
count=0
fail() {
	echo "dpkg-link: $*" >&2
	exit 1
}
pass() {
	count=$((count + 1))
}

for v in 1 2; do
	p=$work/p$v
	for d in info updates parts alternatives triggers; do
		mkdir -p "$p/private/var/lib/dpkg/$d"
	done
	mkdir -p "$p/DEBIAN"
	printf 'Package: dbdirs\nVersion: %s\nArchitecture: all\nMaintainer: PIE <pie@localhost>\nDescription: test\n' "$v" > "$p/DEBIAN/control"
	dpkg-deb --root-owner-group -b "$p" "$work/dbdirs_$v.deb" > /dev/null || fail "cannot build the test package"
done

grep -v '^path-include=' "$source/lib/zfs/dpkg.cfg" > "$work/exclude-only.cfg"

upgrade() {
	name=$1 cfg=$2
	r=$work/root-$name
	db=$r/usr/lib/blueberry-pie-os/dpkg
	mkdir -p "$db/info" "$db/updates" "$r/private/var"
	: > "$db/status"
	if [ "${3:-}" = stage ]; then
		(. "$source/libexec/pie-zfsroot.sh" && db_link "$r") || fail "$name: db_link fails"
		set -- --root="$r" --admindir="$db"
	else
		mkdir -p "$r/private/var/lib"
		ln -s ../../../usr/lib/blueberry-pie-os/dpkg "$r/private/var/lib/dpkg"
		set -- --instdir="$r" --admindir="$r/private/var/lib/dpkg"
	fi
	while IFS= read -r line; do
		case $line in
		path-*) set -- "$@" "--$line" ;;
		esac
	done < "$cfg"
	dbinstall() {
		dpkg --force-not-root --force-script-chrootless --log=/dev/null "$@" \
			-i "$work/dbdirs_$v.deb" > "$work/$name-$v.log" 2>&1
	}
	v=1
	dbinstall "$@" || fail "$name: the first install fails: $(cat "$work/$name-1.log")"
	[ -L "$r/private/var/lib/dpkg" ] || fail "$name: the first install removed the database link"
	v=2
	dbinstall "$@"
}

kept() {
	r=$work/root-$1
	db=$r/usr/lib/blueberry-pie-os/dpkg
	[ -L "$r/private/var/lib/dpkg" ] || fail "$1: the upgrade removed the database link"
	[ "$(readlink "$r/private/var/lib/dpkg")" = ../../../usr/lib/blueberry-pie-os/dpkg ] ||
		fail "$1: the database link points elsewhere"
	for d in info updates parts alternatives triggers; do
		[ -d "$db/$d" ] || fail "$1: the upgrade removed the database's $d directory"
	done
	! grep -q "warning.*/private/var/lib/dpkg" "$work/$1-2.log" || fail "$1: the upgrade warned: $(cat "$work/$1-2.log")"
	[ "$(dpkg-query --admindir="$db" -W -f '${Version}' dbdirs)" = 2 ] || fail "$1: the upgrade did not record version 2"
}

upgrade filters "$source/lib/zfs/dpkg.cfg" || fail "the upgrade fails under lib/zfs/dpkg.cfg: $(cat "$work/filters-2.log")"
kept filters
pass

upgrade stage "$source/lib/zfs/dpkg.cfg" stage || fail "the upgrade in a stage fails under lib/zfs/dpkg.cfg: $(cat "$work/stage-2.log")"
kept stage
pass

upgrade exclude-only "$work/exclude-only.cfg" || :
[ ! -e "$work/root-exclude-only/private/var/lib/dpkg" ] && [ ! -L "$work/root-exclude-only/private/var/lib/dpkg" ] ||
	fail "without the path-include lines the upgrade keeps the link too, so this test no longer shows anything"
pass

echo "dpkg-link: $count cases passed"
