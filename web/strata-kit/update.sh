#!/usr/bin/env bash
# Vendors this repo's Strata web files (the kit's loading shell, the kit, the
# page glue, ...) at pinned versions, and checks that the committed copies
# still match those versions. The same script is used, unchanged, in every
# game that vendors Strata web files; only PIN, SOURCES and patches/ differ.
#
#   web/strata-kit/update.sh                 re-fetch every file at its pin
#   web/strata-kit/update.sh <strata ref>    move the Strata pin, then re-fetch
#   web/strata-kit/update.sh --check         change nothing; exit 1 on drift
#
# Files beside this script:
#   PIN        the Strata commit (40-hex sha) the "strata:" sources come from.
#   SOURCES    one line per vendored file:  <path from repo root>  <source>
#              where <source> is  strata:<path in strata>          (at PIN)
#                             or  <owner>/<repo>@<40-hex sha>:<path>
#              Blank lines and lines starting with # are ignored.
#   patches/   optional *.patch files (unified diffs, paths from the repo
#              root, applied with patch -p1 in name order) for deliberate
#              local edits on top of the fetched files.
#   SHA256SUMS written by this script: the sha256 of every vendored file.
#
# The Strata pin must also agree with the engine the game builds against,
# where the repo records one: strata.ref, a CMakeLists.txt
# `set(<NAME>_STRATA_REF "<sha>" ...)` default, or STRATA_VERSION= in
# tools/build-engine.sh. Moving the pin with <strata ref> moves those too
# (STRATA_VERSION only when <strata ref> is a release tag such as v0.12.1).
#
# Exit status: 0 ok, 1 drift (--check), 2 usage or configuration error,
# 3 a download failed.
# Needs bash, curl, git, patch and sha256sum. STRATA_WEB_RAW overrides the
# raw-file base URL (default https://raw.githubusercontent.com) for tests.
set -euo pipefail

usage() {
  sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
}

die() { echo "update.sh: $1" >&2; exit "${2:-2}"; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
raw="${STRATA_WEB_RAW:-https://raw.githubusercontent.com}"
strata_repo="Preponderous-Software/strata"
strata_git="https://github.com/$strata_repo"

mode=fetch
newref=""
quiet=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --check) mode=check ;;
    -q|--quiet) quiet=1 ;;
    -*) die "unknown option $1 (see --help)" ;;
    *) [ -z "$newref" ] || die "give at most one Strata ref"; newref="$1" ;;
  esac
  shift
done
[ "$mode" = check ] && [ -n "$newref" ] && die "--check takes no Strata ref"

say() { [ "$quiet" = 1 ] || echo "$@"; }

is_sha() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }

# The commit a Strata tag or sha names (full sha), via git ls-remote.
resolve_ref() {
  local ref="$1" out
  if is_sha "$ref"; then echo "$ref"; return; fi
  out="$(git ls-remote "$strata_git" "refs/tags/$ref^{}" "refs/tags/$ref" 2>/dev/null)" \
    || die "could not reach $strata_git" 3
  # An annotated tag lists the commit under ^{}; a light one under the tag.
  local sha
  sha="$(awk '/\^\{\}$/ {print $1; exit}' <<<"$out")"
  [ -n "$sha" ] || sha="$(awk 'NR==1 {print $1}' <<<"$out")"
  is_sha "${sha:-}" || die "Strata has no tag $ref (give a tag like v0.12.1 or a full 40-character sha)"
  echo "$sha"
}

# The release tag at a Strata commit, or nothing.
tag_of() {
  git ls-remote --tags "$strata_git" 2>/dev/null \
    | awk -v s="$1" '$1 == s { sub("refs/tags/", "", $2); sub(/\^\{\}$/, "", $2); print $2; exit }'
}

[ -f "$here/SOURCES" ] || die "no SOURCES file beside $0"
[ -f "$here/PIN" ] || die "no PIN file beside $0"
pin="$(tr -d '[:space:]' < "$here/PIN")"
is_sha "$pin" || die "PIN must hold a full 40-character Strata commit sha, not '$pin'"

# ---- the engine pins this repo records, as "file|kind|value" ----------------
engine_pins() {
  if [ -f "$root/strata.ref" ]; then
    echo "strata.ref|sha|$(tr -d '[:space:]' < "$root/strata.ref")"
  fi
  if [ -f "$root/CMakeLists.txt" ]; then
    sed -nE 's/^[[:space:]]*set\([A-Z0-9_]*STRATA_REF[[:space:]]+"([0-9a-f]{40})".*/\1/p' "$root/CMakeLists.txt" \
      | while read -r s; do echo "CMakeLists.txt|sha|$s"; done
  fi
  if [ -f "$root/tools/build-engine.sh" ]; then
    sed -nE 's/^STRATA_VERSION=([0-9][0-9.]*)$/\1/p' "$root/tools/build-engine.sh" \
      | while read -r v; do echo "tools/build-engine.sh|version|$v"; done
  fi
}

check_engine_pins() {
  local bad=0 file kind value sha
  while IFS='|' read -r file kind value; do
    [ -n "$file" ] || continue
    if [ "$kind" = sha ]; then sha="$value"; else sha="$(resolve_ref "v$value")"; fi
    if [ "$sha" != "$pin" ]; then
      echo "DRIFT  $file builds the engine at Strata $value, but web/strata-kit/PIN is $pin" >&2
      bad=1
    fi
  done < <(engine_pins)
  return $bad
}

# ---- moving the pin ----------------------------------------------------------
if [ -n "$newref" ]; then
  newsha="$(resolve_ref "$newref")"
  newtag="$(tag_of "$newsha")"
  oldpin="$pin"
  while IFS='|' read -r file kind value; do
    [ -n "$file" ] || continue
    case "$kind" in
      sha)
        if [ "$file" = strata.ref ]; then echo "$newsha" > "$root/strata.ref"
        else sed -i "s/\"$value\"/\"$newsha\"/" "$root/$file"; fi ;;
      version)
        [ -n "$newtag" ] || die "tools/build-engine.sh pins a Strata release, but $newsha is not a release tag"
        newver="${newtag#v}"
        sums="$(curl -fsSL "https://github.com/$strata_repo/releases/download/$newtag/SHA256SUMS")" \
          || die "could not download the SHA256SUMS of Strata $newtag" 3
        newsum="$(awk -v f="strata-$newver-wasm32-emscripten.tar.gz" '$2 == f || $2 == "*"f {print $1}' <<<"$sums")"
        [ -n "$newsum" ] || die "Strata $newtag has no wasm32-emscripten tarball"
        sed -i -E "s/^STRATA_VERSION=.*/STRATA_VERSION=$newver/; s/^STRATA_SHA256=.*/STRATA_SHA256=$newsum/" "$root/$file" ;;
    esac
    say "moved the engine pin in $file to ${newtag:-$newsha}"
  done < <(engine_pins)
  echo "$newsha" > "$here/PIN"
  pin="$newsha"
  say "moved web/strata-kit/PIN from $oldpin to $newsha${newtag:+ ($newtag)}"
fi

# ---- building the expected tree ---------------------------------------------
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/tree"

paths=()
while read -r local source extra; do
  case "$local" in ''|'#'*) continue ;; esac
  [ -n "${source:-}" ] && [ -z "${extra:-}" ] || die "SOURCES: expected '<local path> <source>', got '$local ${source:-} ${extra:-}'"
  case "$local" in /*|*..*) die "SOURCES: $local must be a path inside the repo" ;; esac
  case "$source" in
    strata:*) repo="$strata_repo"; sha="$pin"; path="${source#strata:}" ;;
    */*@*:*)
      repo="${source%%@*}"; rest="${source#*@}"; sha="${rest%%:*}"; path="${rest#*:}"
      is_sha "$sha" || die "SOURCES: $source must pin a full 40-character sha" ;;
    *) die "SOURCES: unknown source '$source' (strata:<path> or <owner>/<repo>@<sha>:<path>)" ;;
  esac
  mkdir -p "$work/tree/$(dirname "$local")"
  curl -fsSL --retry 3 -o "$work/tree/$local" "$raw/$repo/$sha/$path" \
    || die "could not download $repo@$sha:$path" 3
  paths+=("$local")
done < "$here/SOURCES"
[ "${#paths[@]}" -gt 0 ] || die "SOURCES lists no files"

if [ -d "$here/patches" ]; then
  for p in "$here"/patches/*.patch; do
    [ -e "$p" ] || continue
    patch -s -p1 -d "$work/tree" --no-backup-if-mismatch < "$p" \
      || die "patches/$(basename "$p") no longer applies to the fetched files; refresh it"
  done
fi

(cd "$work/tree" && sha256sum "${paths[@]}") > "$work/SHA256SUMS"

# ---- check -------------------------------------------------------------------
if [ "$mode" = check ]; then
  drift=0
  for f in "${paths[@]}"; do
    if [ ! -f "$root/$f" ]; then
      echo "DRIFT  $f is listed in SOURCES but missing" >&2; drift=1
    elif ! cmp -s "$work/tree/$f" "$root/$f"; then
      echo "DRIFT  $f differs from its pinned source (run web/strata-kit/update.sh, or record the edit in web/strata-kit/patches/)" >&2
      diff -u --label "pinned/$f" --label "$f" "$work/tree/$f" "$root/$f" 2>/dev/null | head -40 | sed 's/^/       /' >&2 || true
      drift=1
    fi
  done
  if ! cmp -s "$work/SHA256SUMS" "$here/SHA256SUMS" 2>/dev/null; then
    echo "DRIFT  web/strata-kit/SHA256SUMS is out of date (run web/strata-kit/update.sh)" >&2; drift=1
  fi
  check_engine_pins || drift=1
  if [ "$drift" = 0 ]; then
    tag="$(tag_of "$pin")"
    say "strata web files match their pins (Strata ${tag:-$pin}, ${#paths[@]} files)"
  fi
  exit "$drift"
fi

# ---- fetch -------------------------------------------------------------------
for f in "${paths[@]}"; do
  mkdir -p "$root/$(dirname "$f")"
  cp "$work/tree/$f" "$root/$f"
done
cp "$work/SHA256SUMS" "$here/SHA256SUMS"
tag="$(tag_of "$pin")"
say "vendored ${#paths[@]} Strata web files at Strata ${tag:-$pin}"
check_engine_pins || die "the engine pin disagrees with web/strata-kit/PIN (see above)"
