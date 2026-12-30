#!/bin/bash
# lift.sh: the game's x86 code (the EXE and the DLLs it loads) lifted to C++
# in generated/, from your own install (GU_GAME_DIR, the folder with _Bin)
# with the symbols in symbols/ and the manifests in manifest/. Run it after
# the first build (which makes the lifter) and again after changing a
# manifest; then build again. Takes a minute or two.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
[ -f "$here/tools/local.env" ] && . "$here/tools/local.env"
: "${GU_GAME_DIR:?set GU_GAME_DIR to the folder with the game (_Bin, engine)}"
bin="$GU_GAME_DIR/_Bin"
lift="${LIFTER:-$here/out/build/release/x86recomp/tools/lifter/recomp_lift}"
[ -x "$lift" ] || { echo "build first (cmake --preset release && cmake --build --preset release): no $lift"; exit 1; }
cd "$here"
# manifest/modules: the EXE, then each DLL, with the name of its symbols and
# manifest (and where the game's loader puts it, if not at its own base).
args=()
while read -r file name base; do
  case $file in ''|'#'*) continue ;; esac
  [ ${#args[@]} -eq 0 ] && args+=(--exe) || args+=(--module)
  args+=("$bin/$file" --symbols "symbols/$name" --manifest "manifest/$name.manifest")
  [ -n "$base" ] && args+=(--base "$base")
done < manifest/modules
"$lift" "${args[@]}" --out generated
