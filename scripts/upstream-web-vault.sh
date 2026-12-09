#!/usr/bin/env bash
# Read what upstream publishes about the web vault of a Vaultwarden release.
# Pure readers of files: no network, so `make check` proves them offline. The
# update workflow does the downloads and calls these on what it downloaded.
#
#   scripts/upstream-web-vault.sh vault-version DockerSettings.yaml
#       the web vault version Vaultwarden pins (`vault_version:`), e.g. v2026.10.1
#   scripts/upstream-web-vault.sh sha256-of sha256sums.txt NAME
#       the checksum upstream lists for NAME in its sha256sums.txt
#   scripts/upstream-web-vault.sh tree-of ARCHIVE.tar.gz
#       the git tree id of the files inside a source archive (the single
#       top-level directory of the archive is not part of it)
#   scripts/upstream-web-vault.sh verify-signature TARBALL TARBALL.asc [KEY.asc FINGERPRINT]
#       the detached signature that bw_web_builds publishes next to the web
#       vault tarball (NAME.tar.gz.asc) must be a good signature of the tarball
#       by the key pinned below. KEY.asc and FINGERPRINT default to the pinned
#       ones; the arguments exist for the tests, which sign with a throwaway key.
#
# A file that does not have exactly what is asked is refused: exit 1, the reason
# on stderr, nothing on stdout.
set -euo pipefail

# The key that signs the web vault tarballs of bw_web_builds, pinned by its
# fingerprint (the key file is next to the scripts). bw_web_builds does not
# publish the key in its own repository: the tarballs are signed with the
# Vaultwarden security key, whose fingerprint dani-garcia/vaultwarden publishes
# in SECURITY.md ("you can use the following GPG key"), with the keyservers that
# serve it (keys.openpgp.org/search?q=security@vaultwarden.org). The file is
# the key as keys.openpgp.org serves it for that fingerprint. The signature of
# the v2026.10.1 tarball (bw_web_v2026.10.1.tar.gz.asc) is a good signature by
# this key (primary key 13BB..26BC, user id Vaultwarden Security
# <security@vaultwarden.org>). Changing the key is a decision of the maintainer:
# check the new fingerprint at the same place, then change both here.
PINNED_KEY_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/web-vault-signing-key.asc"
PINNED_KEY_FINGERPRINT=13BB3A34C9E380258CE43D595CB150B31F6426BC

fail() {
  echo " !     upstream-web-vault: $*" >&2
  exit 1
}

readable() {
  if [[ ! -f "$1" ]] || [[ ! -r "$1" ]]; then
    fail "cannot read $1"
  fi
}

vault_version_of() {
  local file="$1" lines count value
  readable "$file"
  # Top-level key only: a comment or an indented line is not the setting.
  lines="$(grep -E '^vault_version:' "$file" || true)"
  [[ -n "$lines" ]] || fail "no vault_version in $file"
  count="$(printf '%s\n' "$lines" | wc -l | tr -d ' ')"
  [[ "$count" -eq 1 ]] || fail "vault_version is set more than once in $file"
  value="${lines#vault_version:}"
  value="${value%%#*}" # a trailing comment
  value="$(printf '%s' "$value" | tr -d ' \t"'"'")"
  [[ $value =~ ^v[0-9]{4}\.[0-9]+\.[0-9]+$ ]] || fail "'$value' is not a web vault version (like v2026.10.1)"
  printf '%s\n' "$value"
}

# The lines of sha256sum are "<64 hex>  NAME" ("<64 hex> *NAME" in binary mode).
sha256_from_sums() {
  local file="$1" name="$2" found count sum
  readable "$file"
  found="$(NAME="$name" awk '
    { n = $0; sub(/^[^ ]+ [ *]/, "", n) }
    n == ENVIRON["NAME"] { print $1 }' "$file")"
  [[ -n "$found" ]] || fail "no checksum for $name in $file"
  count="$(printf '%s\n' "$found" | wc -l | tr -d ' ')"
  [[ "$count" -eq 1 ]] || fail "$name is listed more than once in $file"
  sum="$found"
  [[ $sum =~ ^[0-9a-f]{64}$ ]] || fail "the checksum listed for $name is not a sha256 (64 lowercase hex characters)"
  printf '%s\n' "$sum"
}

# The git tree of the files in a source archive, as `git write-tree` computes
# it. GitHub builds the archive with `git archive`, so for a tag it is the tree
# of the tagged commit; the workflow compares it with the tree that the API
# gives for that commit. That ties every file to the commit. (The commit id in
# the header of the tar proves nothing: anyone who makes a tar can write it.)
# The archive is unpacked in a new directory and hashed with no filter, no
# ignore rule and no attribute of its own applied, so that what is hashed is
# what is in the tar. A tree that differs by design (export-ignore,
# export-subst in the repository) makes the comparison fail, never pass.
archive_tree_id() {
  local file="$1" dir tree
  readable "$file"
  dir="$(mktemp -d)"
  mkdir "$dir/files" "$dir/git"
  if ! gzip -dc "$file" 2> /dev/null | tar -x -f - -C "$dir/files" --strip-components=1 2> /dev/null; then
    rm -rf "$dir"
    fail "$file is not an archive that tar can read"
  fi
  # Hermetic git: no user or system configuration, nothing that rewrites files.
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_DIR="$dir/git" GIT_WORK_TREE="$dir/files"
  cd "$dir/files"
  git init -q
  mkdir -p "$GIT_DIR/info"
  echo '* -text -filter -ident -working-tree-encoding' > "$GIT_DIR/info/attributes"
  tree=""
  if git -c core.autocrlf=false -c core.safecrlf=false add --all --force . 2> /dev/null; then
    tree="$(git write-tree 2> /dev/null || true)"
  fi
  rm -rf "$dir"
  [[ $tree =~ ^[0-9a-f]{40}$ ]] || fail "cannot compute the tree of $file"
  printf '%s\n' "$tree"
}

# verify_signature TARBALL ASC [KEY FINGERPRINT]: fail closed. Every way of not
# being sure (no gpgv, no signature, a key that is not the pinned one, a
# signature that is bad, expired, revoked or by another key) is a refusal.
verify_signature() {
  local tarball="$1" sig="$2" key="${3:-$PINNED_KEY_FILE}" want="${4:-$PINNED_KEY_FINGERPRINT}"
  local dir keys primaries fpr status line
  [[ $want =~ ^[0-9A-F]{40}$ ]] || fail "'$want' is not a key fingerprint (40 uppercase hex characters)"
  command -v gpg > /dev/null 2>&1 || fail "gpg is not installed: cannot verify the signature of $tarball"
  command -v gpgv > /dev/null 2>&1 || fail "gpgv is not installed: cannot verify the signature of $tarball"
  readable "$tarball"
  [[ -f "$sig" ]] && [[ -r "$sig" ]] || fail "no signature: cannot read $sig, so the web vault $tarball is not verified. Not updating."
  readable "$key"
  dir="$(mktemp -d)"
  # A home of its own, so that nothing of the machine's keyring is trusted or touched.
  export GNUPGHOME="$dir"
  chmod 700 "$dir"
  # The key file must be one key, and the pinned one: the fingerprint is what is pinned.
  keys="$(gpg --batch --no-autostart --show-keys --with-colons "$key" 2> /dev/null || true)"
  primaries="$(printf '%s\n' "$keys" | grep -c '^pub:' || true)"
  fpr="$(printf '%s\n' "$keys" | awk -F: '/^pub:/ { p = 1; next } /^sub:/ { p = 0 } p && /^fpr:/ { print $10; exit }')"
  if [[ "$primaries" -ne 1 ]] || [[ "$fpr" != "$want" ]]; then
    rm -rf "$dir"
    fail "$key is not the pinned key: it must hold one key with fingerprint $want (found ${fpr:-none}, $primaries key(s))"
  fi
  if ! gpg --batch --no-autostart --dearmor < "$key" > "$dir/key.gpg" 2> /dev/null; then
    rm -rf "$dir"
    fail "cannot read the key $key"
  fi
  # gpgv checks against that keyring alone, with no trust database and no agent.
  status="$(gpgv --status-fd 1 --keyring "$dir/key.gpg" "$sig" "$tarball" 2> /dev/null || true)"
  rm -rf "$dir"
  # A good signature whose primary key is the pinned one, and nothing else said
  # against it (a bad, expired or revoked one, or an error).
  line="$(printf '%s\n' "$status" | grep -E '^\[GNUPG:\] VALIDSIG ' | head -n 1 || true)"
  if printf '%s\n' "$status" | grep -qE '^\[GNUPG:\] (BADSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|ERRSIG|NO_PUBKEY)'; then
    fail "the signature $sig is not a good signature of $tarball by the pinned key $want ($(printf '%s\n' "$status" | grep -E '^\[GNUPG:\] (BADSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|ERRSIG|NO_PUBKEY)' | head -n 1 | cut -d ' ' -f 2)). Not updating."
  fi
  if ! printf '%s\n' "$status" | grep -qE '^\[GNUPG:\] GOODSIG ' || [[ -z "$line" ]]; then
    fail "no good signature of $tarball by the pinned key $want in $sig. Not updating."
  fi
  [[ "${line##* }" = "$want" ]] || fail "the signature $sig is by the key ${line##* }, not the pinned key $want. Not updating."
}

main() {
  case "${1:-}" in
    vault-version)
      [[ "$#" -eq 2 ]] || fail "usage: upstream-web-vault.sh vault-version DockerSettings.yaml"
      vault_version_of "$2"
      ;;
    sha256-of)
      [[ "$#" -eq 3 ]] || fail "usage: upstream-web-vault.sh sha256-of sha256sums.txt NAME"
      sha256_from_sums "$2" "$3"
      ;;
    tree-of)
      [[ "$#" -eq 2 ]] || fail "usage: upstream-web-vault.sh tree-of ARCHIVE.tar.gz"
      archive_tree_id "$2"
      ;;
    verify-signature)
      [[ "$#" -eq 3 ]] || [[ "$#" -eq 5 ]] || fail "usage: upstream-web-vault.sh verify-signature TARBALL TARBALL.asc [KEY.asc FINGERPRINT]"
      verify_signature "${@:2}"
      ;;
    *) fail "usage: upstream-web-vault.sh vault-version|sha256-of|tree-of|verify-signature ARGS..." ;;
  esac
}

main "$@"
