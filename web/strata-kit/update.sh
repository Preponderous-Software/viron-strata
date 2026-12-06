#!/usr/bin/env bash
# Vendors this repo's Strata web files (the kit's loading shell, the kit, the
# page glue, ...) at pinned versions, and checks that the committed copies
# still match those versions. The same script is used, unchanged, in every
# game that vendors Strata web files; only PIN, SOURCES and patches/ differ.
# Its home is Strata's web/kit/update.sh (with web/kit/check-strata-web.sh);
# a game vendors both through its own SOURCES, so --check catches a stale copy.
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
# Moving the pin also re-pins SOURCES lines  Preponderous-Software/strata@<sha>:<path>
# where it changes nothing: when <sha> is the new pin or in its history and the
# file has the same bytes at the new pin, the line becomes  strata:<path>  and
# follows PIN from then on. Every other such line is left as it is. Both are
# reported on stdout, one line each, for a bump's pull request:
#   REPINNED <local path> <old source> strata:<path>
#   KEPT-PIN <local path> <source> changed|not-ancestor|gone
# (changed: other bytes at the new pin; not-ancestor: <sha> is not in the new
# pin's history; gone: the new pin has no such file). No vendored file changes
# because of a re-pin.
#
# Exit status: 0 ok, 1 drift (--check), 2 usage or configuration error,
# 3 a download failed.
# Needs bash, curl, git, patch and sha256sum. For tests, STRATA_WEB_RAW overrides
# the raw-file base URL (default https://raw.githubusercontent.com) and
# STRATA_WEB_GIT the Strata git URL (default https://github.com/Preponderous-Software/strata).
set -euo pipefail

usage() {
  sed -n '2,45p' "$0" | sed 's/^# \{0,1\}//'
}

die() { echo "update.sh: $1" >&2; exit "${2:-2}"; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
raw="${STRATA_WEB_RAW:-https://raw.githubusercontent.com}"
strata_repo="Preponderous-Software/strata"
strata_git="${STRATA_WEB_GIT:-https://github.com/$strata_repo}"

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

# ---- re-pinning Strata files pinned on their own (only when moving the pin) --
# See the header. A line is re-pinned only when the bytes it fetches stay the
# same, so the vendored files (and SHA256SUMS) come out as they would without it.
strata_history=""
in_strata_history() {   # <sha>: is it the pin or an ancestor of it?
  [ "$1" = "$pin" ] && return 0
  if [ -z "$strata_history" ]; then
    strata_history="$work/strata.git"
    # Commits only (no trees or files): enough to walk the history.
    if ! { git clone -q --bare --filter=tree:0 "$strata_git" "$strata_history" 2>/dev/null \
           && git -C "$strata_history" fetch -q origin "$pin" 2>/dev/null; }; then
      die "could not fetch Strata's history from $strata_git" 3
    fi
  fi
  git -C "$strata_history" merge-base --is-ancestor "$1" "$pin" 2>/dev/null
}

fetch_or_gone() {   # <url> <out>: 0 fetched, 1 no such file; dies on other failures
  local rc=0
  curl -fsSL --retry 3 -o "$2" "$1" 2>/dev/null || rc=$?
  case "$rc" in
    0) return 0 ;;
    22|37) return 1 ;;   # HTTP 404 (or a missing file:// file, in tests)
    *) die "could not download $1" 3 ;;
  esac
}

repin_sources() {
  local line lpath source rest sha path changed=0
  : > "$work/SOURCES.new"
  while IFS= read -r line; do
    read -r lpath source _ <<<"$line" || true
    case "$lpath" in ''|'#'*) printf '%s\n' "$line" >> "$work/SOURCES.new"; continue ;; esac
    case "${source:-}" in
      "$strata_repo"@*:*) ;;
      *) printf '%s\n' "$line" >> "$work/SOURCES.new"; continue ;;
    esac
    rest="${source#*@}"; sha="${rest%%:*}"; path="${rest#*:}"
    if ! is_sha "$sha"; then   # the main loop below reports it
      printf '%s\n' "$line" >> "$work/SOURCES.new"; continue
    fi
    if ! in_strata_history "$sha"; then
      echo "KEPT-PIN $lpath $source not-ancestor"
    elif ! fetch_or_gone "$raw/$strata_repo/$pin/$path" "$work/repin-new"; then
      echo "KEPT-PIN $lpath $source gone"
    else
      fetch_or_gone "$raw/$strata_repo/$sha/$path" "$work/repin-old" \
        || die "could not download $strata_repo@$sha:$path" 3
      if cmp -s "$work/repin-old" "$work/repin-new"; then
        line="${line/"$source"/strata:$path}"
        changed=1
        echo "REPINNED $lpath $source strata:$path"
      else
        echo "KEPT-PIN $lpath $source changed"
      fi
    fi
    printf '%s\n' "$line" >> "$work/SOURCES.new"
  done < "$here/SOURCES"
  # A last line with no newline is kept as it was (the loop below skips it too).
  [ -z "$line" ] || printf '%s' "$line" >> "$work/SOURCES.new"
  [ "$changed" = 0 ] || cat "$work/SOURCES.new" > "$here/SOURCES"
}
[ -z "$newref" ] || repin_sources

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
# A changed file is replaced by a rename, not rewritten in place: this script
# and tools/check-strata-web.sh are vendored too, and bash reads a running
# script as it goes. The replaced file keeps its mode.
for f in "${paths[@]}"; do
  mkdir -p "$root/$(dirname "$f")"
  if [ ! -e "$root/$f" ]; then
    cp "$work/tree/$f" "$root/$f"
  elif ! cmp -s "$work/tree/$f" "$root/$f"; then
    cp "$work/tree/$f" "$root/$f.update-sh-new"
    chmod --reference="$root/$f" "$root/$f.update-sh-new"
    mv -f "$root/$f.update-sh-new" "$root/$f"
  fi
done
cp "$work/SHA256SUMS" "$here/SHA256SUMS"
tag="$(tag_of "$pin")"
say "vendored ${#paths[@]} Strata web files at Strata ${tag:-$pin}"
check_engine_pins || die "the engine pin disagrees with web/strata-kit/PIN (see above)"
