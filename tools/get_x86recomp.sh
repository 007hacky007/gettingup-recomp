#!/bin/bash
# vendor/x86recomp: the pinned checkout (X86RECOMP) with this fork's changes
# to it (patches/x86recomp) applied.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d vendor/x86recomp ] && { echo "vendor/x86recomp is already there"; exit 1; }
read -r branch commit < X86RECOMP
git clone -q --branch "$branch" https://github.com/Awis13/x86recomp vendor/x86recomp
git -C vendor/x86recomp checkout -q "$commit"
git -C vendor/x86recomp apply "$PWD"/patches/x86recomp/*.patch
echo "vendor/x86recomp: $commit, patched"
