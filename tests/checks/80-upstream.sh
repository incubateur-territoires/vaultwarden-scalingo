#!/usr/bin/env bash
# scripts/upstream-web-vault.sh (the readers of what upstream publishes) on the
# fixtures in tests/fixtures/upstream, and the rules of the update workflow.
# Offline: the workflow does the downloads, the script only reads files.

# says SCRIPT_ARGS...: run the script; print its stdout, keep stderr for reason.
# upstream_fails REASON ARGS...: the script must fail and say REASON.
upstream_fails() {
  local reason="$1" err
  shift
  if err="$(bash scripts/upstream-web-vault.sh "$@" 2>&1 > /dev/null)"; then
    problem scripts/upstream-web-vault.sh "must refuse ($reason): $*"
  elif ! printf '%s' "$err" | grep -qF -- "$reason"; then
    problem scripts/upstream-web-vault.sh "must say \"$reason\" (got: $err)"
  fi
}

# upstream_says WANT ARGS...: the script must succeed and print exactly WANT.
upstream_says() {
  local want="$1" got
  shift
  if ! got="$(bash scripts/upstream-web-vault.sh "$@" 2> /dev/null)"; then
    problem scripts/upstream-web-vault.sh "must succeed: $*"
  elif [[ "$got" != "$want" ]]; then
    problem scripts/upstream-web-vault.sh "$* must print $want (got: $got)"
  fi
}

# tree_of_altered_archive REPO WORK: commit one more change to REPO (src/main.rs
# altered, same paths), write WORK/altered.tar.gz from it and print its tree.
tree_of_altered_archive() {
  local repo="$1" work="$2"
  (
    cd "$repo" || exit 1
    echo 'fn main() { altered() }' > src/main.rs
    git add --force .
    git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m two
    git archive --format=tar --prefix=project-1.0/ HEAD | gzip -n > "$work/altered.tar.gz"
    git rev-parse 'HEAD^{tree}'
  ) 2> /dev/null
}

# raw_tree_of_hostile_archive WORK: write WORK/hostile.tar.gz (a .gitattributes
# that rewrites line endings and expands $Id$, a CRLF file and a $Id: x$ file)
# and print the tree of the raw bytes, from `hash-object --no-filters` and
# `mktree`, in a repository of its own.
raw_tree_of_hostile_archive() {
  local work="$1" dir blob entries
  dir="$work/hostile/project-1.0"
  mkdir -p "$dir"
  printf '* text eol=crlf ident\n' > "$dir/.gitattributes"
  printf 'one\r\ntwo\r\n' > "$dir/crlf.txt"
  # shellcheck disable=SC2016 # a literal $Id$ keyword, not an expansion
  printf '%s\n' '$Id: expanded by someone$' >"$dir/keyword.txt"
  tar -cf - -C "$work/hostile" project-1.0 | gzip -n > "$work/hostile.tar.gz"
  (
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
    git init -q --bare "$work/hostile-objects.git" || exit 1
    export GIT_DIR="$work/hostile-objects.git"
    entries=""
    for name in .gitattributes crlf.txt keyword.txt; do
      blob="$(git hash-object -w --no-filters "$dir/$name")" || exit 1
      entries="$entries$(printf '100644 blob %s\t%s\n' "$blob" "$name")
"
    done
    printf '%s' "$entries" | git mktree
  ) 2> /dev/null
}

upstream_check() {
  local work sum got altered raw
  work="$(mktemp -d)"
  sum=354de9056c871e48db84975985e7d57c111ac6537bd4e4720488019e8638060f

  # The shapes upstream publishes today (copied from 1.37.5 and v2026.10.1).
  upstream_says "v2026.10.1" vault-version tests/fixtures/upstream/DockerSettings.yaml
  upstream_says "$sum" sha256-of tests/fixtures/upstream/sha256sums.txt bw_web_v2026.10.1.tar.gz
  # A name is matched whole: the signature file next to it is another line.
  upstream_says "652581efc0cb38acd5a0078915a8be7791a8b02d53fe2f49b9969312fe96130c" \
    sha256-of tests/fixtures/upstream/sha256sums.txt bw_web_v2026.10.1.tar.gz.asc

  # vault_version: quotes or none, a trailing comment; a commented or indented line is not the key.
  printf '# vault_version: "v2000.1.1"\nvault_version: v2026.10.1 # pinned\n  vault_version: "v2000.2.2"\n' > "$work/plain.yaml"
  upstream_says "v2026.10.1" vault-version "$work/plain.yaml"
  printf "vault_version: 'v2026.10.1'\n" > "$work/single.yaml"
  upstream_says "v2026.10.1" vault-version "$work/single.yaml"

  # Anything else is refused with a reason, and nothing is printed.
  printf 'debian_version: trixie\n' > "$work/none.yaml"
  upstream_fails "no vault_version" vault-version "$work/none.yaml"
  printf 'vault_version: "v2026.10.1"\nvault_version: "v2026.11.0"\n' > "$work/twice.yaml"
  upstream_fails "more than once" vault-version "$work/twice.yaml"
  printf 'vault_version: "latest"\n' > "$work/latest.yaml"
  upstream_fails "not a web vault version" vault-version "$work/latest.yaml"
  printf 'vault_version: ""\n' > "$work/empty.yaml"
  upstream_fails "not a web vault version" vault-version "$work/empty.yaml"
  printf 'vault_version: "v2026.10.1/../x"\n' > "$work/path.yaml"
  upstream_fails "not a web vault version" vault-version "$work/path.yaml"
  upstream_fails "cannot read" vault-version "$work/absent.yaml"

  upstream_fails "no checksum for bw_web_v2026.11.0.tar.gz" sha256-of tests/fixtures/upstream/sha256sums.txt bw_web_v2026.11.0.tar.gz
  upstream_fails "no checksum for bw_web_v2026.10.1" sha256-of tests/fixtures/upstream/sha256sums.txt bw_web_v2026.10.1
  printf '%s  a.tar.gz\n%s  a.tar.gz\n' "$sum" "$sum" > "$work/dup.txt"
  upstream_fails "more than once" sha256-of "$work/dup.txt" a.tar.gz
  printf '%s  a.tar.gz\n' "${sum%?}" > "$work/short.txt"
  upstream_fails "not a sha256" sha256-of "$work/short.txt" a.tar.gz
  printf '%s  a.tar.gz\n' "$(printf '%s' "$sum" | tr a-f A-F)" > "$work/upper.txt"
  upstream_fails "not a sha256" sha256-of "$work/upper.txt" a.tar.gz
  : > "$work/empty.txt"
  upstream_fails "no checksum for a.tar.gz" sha256-of "$work/empty.txt" a.tar.gz
  upstream_fails "cannot read" sha256-of "$work/absent.txt" a.tar.gz

  upstream_fails "usage" vault-version
  upstream_fails "usage" sha256-of tests/fixtures/upstream/sha256sums.txt
  upstream_fails "usage" nothing-like-this x

  # tree-of: the git tree of the files inside a source archive, read from a gzip
  # like the ones GitHub serves (one top-level directory, `git archive` layout).
  # The workflow compares it with the tree of the commit that the API names for
  # the tag: that is what ties the files to the commit, not the header of the tar.
  local repo tree
  repo="$work/repo"
  mkdir "$repo"
  (
    cd "$repo" || exit 1
    git init -q .
    mkdir src
    echo hello > src/main.rs
    printf '#!/bin/sh\n' > run.sh
    chmod +x run.sh
    ln -s src/main.rs link
    printf 'ignored.txt\n' > .gitignore
    echo kept > ignored.txt
    git add --force .
    git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m one
    git archive --format=tar --prefix=project-1.0/ HEAD > "$work/genuine.tar"
    gzip -n < "$work/genuine.tar" > "$work/genuine.tar.gz"
    git rev-parse 'HEAD^{tree}' > "$work/tree.txt"
  ) > /dev/null 2>&1
  tree="$(cat "$work/tree.txt" 2> /dev/null)"
  if [[ ! $tree =~ ^[0-9a-f]{40}$ ]]; then
    problem scripts/upstream-web-vault.sh "the test could not make a git archive"
  else
    # Executable bit, symlink and a file that .gitignore names all count.
    upstream_says "$tree" tree-of "$work/genuine.tar.gz"
    # The same paths with one file altered: the tree is the tree of the altered
    # files (a hash of the names alone would give the genuine one).
    if ! altered="$(tree_of_altered_archive "$repo" "$work")" || [[ "$altered" = "$tree" ]]; then
      problem scripts/upstream-web-vault.sh "the test could not make an archive with the same paths and one altered file"
    else
      upstream_says "$altered" tree-of "$work/altered.tar.gz"
    fi
    # A hostile .gitattributes (text eol=crlf, ident) with a CRLF file and a
    # $Id$ keyword: what is hashed is what is in the tar, so the tree is the one
    # of the raw bytes. Without the attributes git itself puts in the repository
    # (info/attributes, which wins over the file) the CRLF and the keyword would
    # be rewritten and the tree would differ.
    if ! raw="$(raw_tree_of_hostile_archive "$work")" || [[ ! $raw =~ ^[0-9a-f]{40}$ ]]; then
      problem scripts/upstream-web-vault.sh "the test could not make an archive with a hostile .gitattributes"
    else
      upstream_says "$raw" tree-of "$work/hostile.tar.gz"
    fi
    # A tar whose header names the genuine commit but whose files are others:
    # `git get-tar-commit-id` accepts it, the tree must not match.
    mkdir "$work/evil" "$work/evil/project-1.0" "$work/evil/project-1.0/src"
    echo 'fn main() { evil() }' > "$work/evil/project-1.0/src/main.rs"
    { head -c 1024 "$work/genuine.tar"; tar -cf - -C "$work/evil" project-1.0; } | gzip -n > "$work/lying.tar.gz"
    if [[ -z "$(gzip -dc "$work/lying.tar.gz" | git get-tar-commit-id 2> /dev/null)" ]]; then
      problem scripts/upstream-web-vault.sh "the test could not make a tar that lies about its commit"
    else
      got="$(bash scripts/upstream-web-vault.sh tree-of "$work/lying.tar.gz" 2> /dev/null || true)"
      if [[ -z "$got" ]] || [[ "$got" = "$tree" ]]; then
        problem scripts/upstream-web-vault.sh "tree-of must give another tree for a tar that lies about its commit (got: ${got:-nothing})"
      fi
    fi
  fi
  printf 'not a tar' | gzip -n > "$work/not-tar.tar.gz"
  upstream_fails "not an archive" tree-of "$work/not-tar.tar.gz"
  upstream_fails "cannot read" tree-of "$work/absent.tar.gz"
  upstream_fails "usage" tree-of

  rm -rf "$work"
}

upstream_check

# throwaway_key HOME NAME: make a key with no passphrase in the gpg home HOME
# (a short path under /tmp: gpg-agent's socket lives there and its path cannot
# be long), export its public half to HOME/NAME.asc and print its fingerprint.
throwaway_key() {
  local home="$1" name="$2"
  GNUPGHOME="$home" gpg --batch --pinentry-mode loopback --passphrase '' \
    --quick-generate-key "Throwaway $name <$name@example.com>" ed25519 sign never > /dev/null 2>&1 || return 1
  GNUPGHOME="$home" gpg --batch --armor --export "$name@example.com" > "$home/$name.asc" 2> /dev/null || return 1
  GNUPGHOME="$home" gpg --batch --with-colons --fingerprint "$name@example.com" 2> /dev/null \
    | awk -F: '/^fpr:/ { print $10; exit }'
}

# The signature of the web vault tarball (scripts/upstream-web-vault.sh
# verify-signature), on a tarball signed by throwaway keys made here: no
# network, nothing committed that looks like a real key.
signature_check() {
  local home work fpr_good fpr_other tar asc
  work="$(mktemp -d)"
  home="$(mktemp -d /tmp/gpg-check.XXXXXX)"
  chmod 700 "$home"
  if ! fpr_good="$(throwaway_key "$home" good)" || ! fpr_other="$(throwaway_key "$home" other)" ||
    [[ ! $fpr_good =~ ^[0-9A-F]{40}$ || ! $fpr_other =~ ^[0-9A-F]{40}$ ]]; then
    problem scripts/upstream-web-vault.sh "the test could not make throwaway gpg keys"
  else
    tar="$work/bw_web_v1.tar.gz"
    asc="$tar.asc"
    printf 'web vault\n' > "$tar"
    GNUPGHOME="$home" gpg --batch --armor --detach-sign --local-user "$fpr_good" --output "$asc" "$tar" > /dev/null 2>&1
    GNUPGHOME="$home" gpg --batch --armor --detach-sign --local-user "$fpr_other" --output "$work/other.asc" "$tar" > /dev/null 2>&1

    # A good signature by the pinned key passes, and prints nothing.
    upstream_says "" verify-signature "$tar" "$asc" "$home/good.asc" "$fpr_good"

    # Everything else is refused, with a reason.
    printf 'web vault, altered\n' > "$work/altered.tar.gz"
    upstream_fails "not a good signature" verify-signature "$work/altered.tar.gz" "$asc" "$home/good.asc" "$fpr_good"
    # Signed by another key: unknown to the pinned keyring.
    upstream_fails "not a good signature" verify-signature "$tar" "$work/other.asc" "$home/good.asc" "$fpr_good"
    upstream_fails "no signature" verify-signature "$tar" "$work/absent.asc" "$home/good.asc" "$fpr_good"
    : > "$work/empty.asc"
    upstream_fails "no good signature" verify-signature "$tar" "$work/empty.asc" "$home/good.asc" "$fpr_good"
    printf 'not a signature\n' > "$work/garbage.asc"
    upstream_fails "no good signature" verify-signature "$tar" "$work/garbage.asc" "$home/good.asc" "$fpr_good"
    # The key file is not the key that the fingerprint pins: the wrong key, a
    # swapped file, two keys, no key, or a fingerprint changed alone.
    upstream_fails "is not the pinned key" verify-signature "$tar" "$asc" "$home/other.asc" "$fpr_good"
    upstream_fails "is not the pinned key" verify-signature "$tar" "$asc" "$home/good.asc" "$fpr_other"
    cat "$home/good.asc" "$home/other.asc" > "$work/two-keys.asc"
    upstream_fails "is not the pinned key" verify-signature "$tar" "$asc" "$work/two-keys.asc" "$fpr_good"
    upstream_fails "is not the pinned key" verify-signature "$tar" "$asc" tests/fixtures/upstream/sha256sums.txt "$fpr_good"
    upstream_fails "not a key fingerprint" verify-signature "$tar" "$asc" "$home/good.asc" "${fpr_good%????}"
    upstream_fails "not a key fingerprint" verify-signature "$tar" "$asc" "$home/good.asc" "$(printf '%s' "$fpr_good" | tr A-F a-f)"
    upstream_fails "cannot read" verify-signature "$work/absent.tar.gz" "$asc" "$home/good.asc" "$fpr_good"
    upstream_fails "cannot read" verify-signature "$tar" "$asc" "$work/absent-key.asc" "$fpr_good"
    # The key pinned in the repository: a signature by a throwaway key is not
    # one of its signatures. ("is not the pinned key" instead would mean that
    # the key file of the repository is not the key of the pinned fingerprint.)
    upstream_fails "not a good signature" verify-signature "$tar" "$asc"
    upstream_fails "usage" verify-signature "$tar"
  fi
  GNUPGHOME="$home" gpgconf --kill all > /dev/null 2>&1 || true
  rm -rf "$home" "$work"
}

if require_tool gpg && require_tool gpgv; then
  signature_check
fi

# check_update_workflow FILE: the update workflow runs weekly and by hand, and
# every script it names exists (a renamed script must not leave it broken until
# the next upstream release).
check_update_workflow() {
  local file="$1" script report line
  report="$(ruby -ryaml -e '
    doc = YAML.safe_load(File.read(ARGV[0]), aliases: true)
    on = doc["on"] || doc[true] || {}
    puts "must run on a schedule" unless on.is_a?(Hash) && on.key?("schedule")
    puts "must have a workflow_dispatch trigger" unless on.is_a?(Hash) && on.key?("workflow_dispatch")
    jobs = (doc["jobs"] || {}).values.select { |j| j.is_a?(Hash) }
    puts "must not run twice at once (no concurrency group)" unless doc.key?("concurrency") || jobs.any? { |j| j.key?("concurrency") }
    jobs.flat_map { |j| j["steps"] || [] }.each do |step|
      next unless step.is_a?(Hash) && step["uses"].to_s.start_with?("actions/checkout@")
      puts "must not keep the token in .git/config (checkout needs persist-credentials: false)" unless (step["with"] || {})["persist-credentials"] == false
    end
    # The step that unpacks the downloads makes no API call: no token for it,
    # from its own env, from the env of its job or from the env of the workflow
    # (gh reads GH_TOKEN, then GITHUB_TOKEN).
    env_of = lambda { |h| h.is_a?(Hash) && h["env"].is_a?(Hash) ? h["env"] : {} }
    doc_env = env_of.call(doc)
    jobs.each do |job|
      job_env = env_of.call(job)
      (job["steps"] || []).each do |step|
        next unless step.is_a?(Hash) && step["run"].to_s.include?("scripts/upstream-web-vault.sh")
        puts "the step #{step["name"].inspect} has no token and must not call the GitHub API (unauthenticated calls share the limit of the runner address): look it up in the step that has the token" if step["run"].to_s =~ /api\.github\.com|gh api/
        names = (doc_env.keys + job_env.keys + env_of.call(step).keys) & %w[GH_TOKEN GITHUB_TOKEN]
        puts "the step #{step["name"].inspect} reads downloads and must not have the job token (#{names.uniq.join(", ")}) in its env" unless names.empty?
      end
    end
  ' "$file" 2>&1)"
  while IFS= read -r line; do
    [[ -n "$line" ]] && problem "$file" "$line"
  done <<EOF
$report
EOF
  if grep -qE 'Merge or close it, then' "$file"; then
    problem "$file" "a notice promises a version once the open bump is merged or closed (after a merge nothing is proposed, after a close the next run fails on the kept branch): say 'Merge or close it first'"
  fi
  if grep -qE 'commits/[$]' "$file"; then
    problem "$file" "asks the API for a commit by a bare name: use commits/refs/tags/NAME (a branch of the same name answers too)"
  fi
  # Fail closed: the web vault tarball is verified against its signature, and
  # the verdict is not swallowed.
  if ! grep -qE 'scripts/upstream-web-vault\.sh verify-signature ' "$file"; then
    problem "$file" "must verify the signature of the web vault (scripts/upstream-web-vault.sh verify-signature)"
  elif grep -E 'upstream-web-vault\.sh verify-signature ' "$file" | grep -qE '[|][|]|[|] *true|;[[:space:]]*true'; then
    problem "$file" "must not ignore a failed signature check of the web vault (no || after verify-signature)"
  fi
  while IFS= read -r script; do
    [[ -n "$script" ]] || continue
    [[ -f "$script" ]] || problem "$file" "names $script, which does not exist"
  done <<EOF
$(grep -ohE 'scripts/[A-Za-z0-9_./-]+\.sh' "$file" | sort -u)
EOF
}

expect_problem "must run on a schedule" check_update_workflow tests/fixtures/upstream/update-no-schedule.yml
expect_problem "must have a workflow_dispatch trigger" check_update_workflow tests/fixtures/upstream/update-no-dispatch.yml
expect_problem "scripts/absent.sh, which does not exist" check_update_workflow tests/fixtures/upstream/update-missing-script.yml

expect_problem "no concurrency group" check_update_workflow tests/fixtures/upstream/update-no-concurrency.yml
expect_problem "persist-credentials: false" check_update_workflow tests/fixtures/upstream/update-persists-credentials.yml
expect_problem "by a bare name" check_update_workflow tests/fixtures/upstream/update-bare-tag.yml
expect_problem "must not have the job token" check_update_workflow tests/fixtures/upstream/update-token-in-download.yml
expect_problem "must not call the GitHub API" check_update_workflow tests/fixtures/upstream/update-api-call-in-download.yml
expect_problem "must not have the job token" check_update_workflow tests/fixtures/upstream/update-token-in-job-env.yml
expect_problem "must not have the job token" check_update_workflow tests/fixtures/upstream/update-token-in-workflow-env.yml
expect_problem "must not have the job token" check_update_workflow tests/fixtures/upstream/update-github-token-in-download.yml
expect_problem "Merge or close it first" check_update_workflow tests/fixtures/upstream/update-notice-then.yml
expect_problem "must verify the signature of the web vault" check_update_workflow tests/fixtures/upstream/update-no-signature.yml
expect_problem "must not ignore a failed signature check" check_update_workflow tests/fixtures/upstream/update-ignored-signature.yml

if [[ -f .github/workflows/update.yml ]]; then
  check_update_workflow .github/workflows/update.yml
  check_dispatch_targets .github/workflows/update.yml
else
  problem .github/workflows/update.yml "file is missing"
fi
