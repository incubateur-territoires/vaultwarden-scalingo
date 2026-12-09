#!/usr/bin/env bash
# Scalingo `web` process: check the environment, derive what Vaultwarden needs
# from the platform variables, then start the binary. Nothing here prints
# DATABASE_URL, AWS_* or ADMIN_TOKEN.
set -eu

APP_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VAULTWARDEN_HOME="${VAULTWARDEN_HOME:-$APP_ROOT/vaultwarden}"

# shellcheck source=scripts/lib/kv.sh
. "$APP_ROOT/scripts/lib/kv.sh"

DATABASE_URL="${DATABASE_URL:-${SCALINGO_POSTGRESQL_URL:-}}"

# Validation: every problem is reported, then nothing starts.
problems=0
fail() {
  echo " !     $*" >&2
  problems=$((problems + 1))
}

if [[ -z "$DATABASE_URL" ]]; then
  fail "NO DATABASE_URL FOUND! Please provision a PostgreSQL addon."
fi

DOMAIN="${DOMAIN:-}"
case "$DOMAIN" in
  "")
    fail "DOMAIN is not set. Set it to the public HTTPS address of this app, for example https://my-vault.osc-fr1.scalingo.io"
    ;;
  https://*) ;;
  *)
    fail "DOMAIN must start with https:// (got: $DOMAIN)."
    ;;
esac

S3_BUCKET="${S3_BUCKET:-}"
S3_ENDPOINT="${S3_ENDPOINT:-}"
S3_REGION="${S3_REGION:-}"
AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-}"
AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-}"
[[ -n "$S3_BUCKET" ]] || fail "S3_BUCKET is not set. Vaultwarden needs an S3 bucket because Scalingo's disk is erased at every restart. See the README, section 'Storage'."
[[ -n "$S3_ENDPOINT" ]] || fail "S3_ENDPOINT is not set. Vaultwarden needs an S3 bucket because Scalingo's disk is erased at every restart. See the README, section 'Storage'."
[[ -n "$S3_REGION" ]] || fail "S3_REGION is not set. Vaultwarden needs an S3 bucket because Scalingo's disk is erased at every restart. See the README, section 'Storage'."
[[ -n "$AWS_ACCESS_KEY_ID" ]] || fail "AWS_ACCESS_KEY_ID is not set. Vaultwarden needs an S3 bucket because Scalingo's disk is erased at every restart. See the README, section 'Storage'."
[[ -n "$AWS_SECRET_ACCESS_KEY" ]] || fail "AWS_SECRET_ACCESS_KEY is not set. Vaultwarden needs an S3 bucket because Scalingo's disk is erased at every restart. See the README, section 'Storage'."

# The endpoint is the region endpoint (https://s3.fr-par.scw.cloud), never the
# bucket address. Vaultwarden's S3 client (opendal 0.59.5, s3 backend.rs,
# build_endpoint) strips "//<bucket>." from the endpoint, so storage would work
# with a bucket address; the guard is here for the CSP origin computed below,
# which would become https://<bucket>.<bucket>.<host>. Do not drop the guard
# because storage works without it.
if [[ -n "$S3_BUCKET" ]] && [[ -n "$S3_ENDPOINT" ]]; then
  s3_authority="$(printf '%s' "$S3_ENDPOINT" | tr '[:upper:]' '[:lower:]')"
  s3_authority="${s3_authority#*://}"
  s3_authority="${s3_authority%%/*}"
  case "$s3_authority" in
    "$(printf '%s' "$S3_BUCKET" | tr '[:upper:]' '[:lower:]')".*)
      fail "S3_ENDPOINT must be the region endpoint, not the bucket address: remove '$S3_BUCKET.' from it (got: $S3_ENDPOINT)."
      ;;
  esac
fi

# The class lands in the storage URI: letters, digits and _ only, so the value
# cannot add other URI options.
S3_STORAGE_CLASS="${S3_STORAGE_CLASS:-STANDARD}"
case "$S3_STORAGE_CLASS" in
  *[!ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_]*)
    fail "S3_STORAGE_CLASS must contain only uppercase letters, digits and _ (got: $S3_STORAGE_CLASS)."
    ;;
esac

if [[ "$problems" -gt 0 ]]; then
  exit 1
fi

# Path-style providers need virtual host style off. The credentials stay in
# AWS_* (the standard chain), never in the URI.
virtual_host_style=true
if [[ "$(printf '%s' "${S3_PATH_STYLE:-}" | tr '[:upper:]' '[:lower:]')" = "true" ]]; then
  virtual_host_style=false
fi

# Vaultwarden 1.37.5 (src/storage.rs, operator_for_path) sets the storage class
# to INTELLIGENT_TIERING unless the URI has default_storage_class. That class is
# AWS-only and most S3-compatible providers refuse it (InvalidStorageClass), so
# the URI always carries one: STANDARD unless S3_STORAGE_CLASS says otherwise.

# File Sends and attachments download from a presigned S3 URL (Vaultwarden
# 1.37.5, src/api/core/sends.rs download_url -> presign_read), fetched by the
# web vault from the browser, so its connect-src must allow that origin:
# https://<bucket>.<endpoint host> in virtual host style, the endpoint origin
# in path style. The endpoint is read as opendal 0.59.5 reads it
# (build_endpoint, ENDPOINT_TEMPLATES): without a scheme it is https, and
# https://s3.amazonaws.com becomes https://s3.<region>.amazonaws.com, the host
# of the presigned URL (the region is required above, so it is always known).
# ALLOWED_CONNECT_SRC is a whitespace-separated list, each entry an https://
# URL (src/config.rs validation, src/util.rs CSP): the operator's entries are
# kept and the origin is appended once. An http endpoint cannot be allowed
# (Vaultwarden would refuse to start), so it is left alone. A config.json
# saved from the /admin page overrides this environment variable.
case "$(printf '%s' "$S3_ENDPOINT" | tr '[:upper:]' '[:lower:]')" in
  http://*) ;;
  *)
    s3_authority="${S3_ENDPOINT#*://}"
    s3_authority="${s3_authority%%/*}"
    s3_rest="$(printf '%s' "${S3_ENDPOINT#*://}" | tr '[:upper:]' '[:lower:]')"
    case "${s3_rest%/}" in
      s3.amazonaws.com | s3.amazonaws.com:443) s3_authority="s3.$S3_REGION.amazonaws.com" ;;
    esac
    if [[ "$virtual_host_style" = true ]]; then
      s3_origin="https://$S3_BUCKET.$s3_authority"
    else
      s3_origin="https://$s3_authority"
    fi
    s3_origin_lc="$(printf '%s' "$s3_origin" | tr '[:upper:]' '[:lower:]')"
    s3_allowed=false
    for s3_entry in ${ALLOWED_CONNECT_SRC:-}; do
      if [[ "$(printf '%s' "$s3_entry" | tr '[:upper:]' '[:lower:]')" = "$s3_origin_lc" ]]; then
        s3_allowed=true
      fi
    done
    if [[ "$s3_allowed" = false ]]; then
      ALLOWED_CONNECT_SRC="${ALLOWED_CONNECT_SRC:+$ALLOWED_CONNECT_SRC }$s3_origin"
    fi
    export ALLOWED_CONNECT_SRC
    ;;
esac

# Forced: what the platform and the storage design require.
export DATABASE_URL
export ROCKET_ADDRESS=0.0.0.0
export ROCKET_PORT="${PORT:-8000}"
export DATA_FOLDER="s3://$S3_BUCKET/vaultwarden?endpoint=$S3_ENDPOINT&region=$S3_REGION&enable_virtual_host_style=$virtual_host_style&default_storage_class=$S3_STORAGE_CLASS"

# Defaults the operator may override. Temporary files and templates stay local.
export DATABASE_MAX_CONNS="${DATABASE_MAX_CONNS:-5}"
export WEB_VAULT_ENABLED="${WEB_VAULT_ENABLED:-true}"
export WEB_VAULT_FOLDER="${WEB_VAULT_FOLDER:-$VAULTWARDEN_HOME/web-vault}"
export TMP_FOLDER="${TMP_FOLDER:-${TMPDIR:-/tmp}/vaultwarden}"
export TEMPLATES_FOLDER="${TEMPLATES_FOLDER:-$VAULTWARDEN_HOME/templates}"

# The admin form says "leave it empty to disable": an empty token must not
# reach Vaultwarden.
if [[ -z "${ADMIN_TOKEN:-}" ]]; then
  unset ADMIN_TOKEN
fi

# The version is cosmetic: a missing manifest is not worth a line on stderr. A
# manifest that exists but cannot be parsed (a duplicated key) still is.
version=unknown
if [[ -f "$VAULTWARDEN_HOME/manifest" ]]; then
  version="$(read_kv "$VAULTWARDEN_HOME/manifest" VAULTWARDEN_VERSION)" || version=unknown
fi
echo "-----> Starting Vaultwarden $version (attachments, Sends and keys stored in s3://$S3_BUCKET)"

exec "$VAULTWARDEN_HOME/vaultwarden"
