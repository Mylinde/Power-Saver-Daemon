#!/bin/sh
# Exercise sysfs helpers on temporary files, never on the running system.
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
eval "$(sed -n '/^write_to_sysfs() {$/,/^}$/p' "$repo_dir/psd.in")"
eval "$(sed -n '/^write_pattern_to_sysfs() {$/,/^}$/p' "$repo_dir/psd.in")"

test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT HUP INT TERM
mkdir -p "$test_dir/policy0" "$test_dir/policy1" "$test_dir/policy2"
for dir in "$test_dir"/policy*; do
    command printf '%s\n' performance > "$dir/governor"
done

fail() { command printf 'FAIL: %s\n' "$*" >&2; exit 1; }
assert_all() {
    for file in "$test_dir"/policy*/governor; do
        [ "$(command cat "$file")" = "$1" ] || fail "$file was not set to $1"
    done
}

# Already matching first policy must not prevent updates to later policies.
command printf '%s\n' powersave > "$test_dir/policy0/governor"
write_pattern_to_sysfs powersave "$test_dir/policy*/governor" || fail 'write failed'
assert_all powersave

# A successful write to the first policy must not end the loop either.
write_pattern_to_sysfs performance "$test_dir/policy*/governor" || fail 'write failed'
assert_all performance

# Simulate a first-file write failure; subsequent policies must still be updated.
printf() {
    if [ "${fail_next_write:-0}" = 1 ]; then
        fail_next_write=0
        return 1
    fi
    command printf "$@"
}
fail_next_write=1
if write_pattern_to_sysfs powersave "$test_dir/policy*/governor"; then
    fail 'write failure was not reported'
fi
for file in "$test_dir/policy1/governor" "$test_dir/policy2/governor"; do
    [ "$(command cat "$file")" = powersave ] || fail 'write failure skipped later policy'
done

# Verification failures also propagate without skipping subsequent policies.
cat() {
    case "$1" in
        */policy0/governor) command printf '%s\n' unexpected ;;
        *) command cat "$@" ;;
    esac
}
command printf '%s\n' powersave > "$test_dir/policy0/governor"
if write_pattern_to_sysfs performance "$test_dir/policy*/governor"; then
    fail 'read-back mismatch was not reported'
fi
assert_all performance

command printf '%s\n' 'Sysfs pattern regression tests passed.'