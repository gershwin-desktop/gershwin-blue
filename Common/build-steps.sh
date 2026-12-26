# Sourced by each backend's build.sh, which sets "name" (what it builds) and
# "out" (where), so that a build says what it is doing.
#
# Copyright (c) 2026 Simon Peter
#
# SPDX-License-Identifier: BSD-2-Clause

# A step about to be taken.
say() {
    printf '==> %s: %s\n' "$name" "$*"
}

# Runs a command, showing its output and keeping it in $out/build.log too.
# Fails when the command does, which a pipe into tee alone would hide.
run() {
    { rc=0; "$@" 2>&1 || rc=$?; echo "$rc" > "$out/status"; } |
        tee -a "$out/build.log"
    return "$(cat "$out/status")"
}

# The end of a build that did not work: "failed Configuring".
failed() {
    echo "==> $name: $* failed; the whole output is in $out/build.log" >&2
    exit 1
}
