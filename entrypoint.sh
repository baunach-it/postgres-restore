#!/bin/bash
set -euo pipefail

trap 'echo "ERROR: command failed (line $LINENO): $BASH_COMMAND" >&2' ERR

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

POSTGRES_RESTORE_TARGET_DB_HOST="${POSTGRES_RESTORE_TARGET_DB_HOST:-}"
POSTGRES_RESTORE_TARGET_DB_PORT="${POSTGRES_RESTORE_TARGET_DB_PORT:-}"
POSTGRES_RESTORE_TARGET_USER="${POSTGRES_RESTORE_TARGET_USER:-}"
POSTGRES_RESTORE_TARGET_PASSWORD="${POSTGRES_RESTORE_TARGET_PASSWORD:-}"
POSTGRES_RESTORE_TARGET_DB_NAME="${POSTGRES_RESTORE_TARGET_DB_NAME:-}"
POSTGRES_RESTORE_AWS_S3_BUCKET="${POSTGRES_RESTORE_AWS_S3_BUCKET:-}"
POSTGRES_RESTORE_AWS_S3_PATH="${POSTGRES_RESTORE_AWS_S3_PATH:-}"
POSTGRES_RESTORE_S3_ENDPOINT="${POSTGRES_RESTORE_S3_ENDPOINT:-}"
POSTGRES_RESTORE_LIBSODIUM_KEY="${POSTGRES_RESTORE_LIBSODIUM_KEY:-}"
DUMPFILE="${POSTGRES_RESTORE_DUMPFILE:-}"
POSTGRES_RESTORE_ON_ERROR_STOP="${POSTGRES_RESTORE_ON_ERROR_STOP:-true}"

if [ -z "$DUMPFILE" ]; then
  fail "Usage: missing ENV POSTGRES_RESTORE_DUMPFILE <dumpfile>"
fi

case "$POSTGRES_RESTORE_ON_ERROR_STOP" in
  true)
    # One transaction: the first SQL error rolls everything back, a half restore is worthless
    PSQL_ERROR_ARGS=(-v ON_ERROR_STOP=1 --single-transaction)
    ;;
  false)
    # Without ON_ERROR_STOP a single transaction would turn every line after an error into an error
    PSQL_ERROR_ARGS=()
    echo "WARNING: POSTGRES_RESTORE_ON_ERROR_STOP=false, SQL errors are skipped and the restore may be incomplete; only meant for legacy dumps with OWNER/GRANT lines for missing roles" >&2
    ;;
  *)
    fail "POSTGRES_RESTORE_ON_ERROR_STOP must be true or false, got: $POSTGRES_RESTORE_ON_ERROR_STOP"
    ;;
esac

if [ -n "${POSTGRES_RESTORE_AWS_CLI_VERSION:-}" ]; then
  echo "WARNING: POSTGRES_RESTORE_AWS_CLI_VERSION is ignored, AWS CLI no longer used (downloads go through wal-g)" >&2
fi

# Exported only when set, so wal-g falls back to its own defaults instead of empty values
export_if_set() {
  if [ -n "$2" ]; then
    export "$1=$2"
  fi
}

export_if_set AWS_ACCESS_KEY_ID "${POSTGRES_RESTORE_AWS_ACCESS_KEY_ID:-}"
export_if_set AWS_SECRET_ACCESS_KEY "${POSTGRES_RESTORE_AWS_SECRET_ACCESS_KEY:-}"
export_if_set AWS_REGION "${POSTGRES_RESTORE_AWS_DEFAULT_REGION:-}"
export_if_set AWS_ENDPOINT "$POSTGRES_RESTORE_S3_ENDPOINT"
if [ -n "$POSTGRES_RESTORE_S3_ENDPOINT" ]; then
  export AWS_S3_FORCE_PATH_STYLE="${POSTGRES_RESTORE_S3_FORCE_PATH_STYLE:-true}"
else
  export AWS_S3_FORCE_PATH_STYLE="${POSTGRES_RESTORE_S3_FORCE_PATH_STYLE:-false}"
fi
export WALG_S3_PREFIX="s3://$POSTGRES_RESTORE_AWS_S3_BUCKET/${POSTGRES_RESTORE_AWS_S3_PATH%/}"

if [ -n "$POSTGRES_RESTORE_LIBSODIUM_KEY" ]; then
  export WALG_LIBSODIUM_KEY="$POSTGRES_RESTORE_LIBSODIUM_KEY"
  export WALG_LIBSODIUM_KEY_TRANSFORM="${POSTGRES_RESTORE_LIBSODIUM_KEY_TRANSFORM:-base64}"
else
  unset WALG_LIBSODIUM_KEY
fi

RESTORE_FILE="/restore/$DUMPFILE"

if [ -n "$POSTGRES_RESTORE_AWS_S3_BUCKET" ] && [ -n "$POSTGRES_RESTORE_AWS_S3_PATH" ]; then
  if [ -n "$POSTGRES_RESTORE_S3_ENDPOINT" ]; then
    echo "Using custom S3 endpoint: $POSTGRES_RESTORE_S3_ENDPOINT"
  fi
  echo "Downloading dump file from S3: $WALG_S3_PREFIX/$DUMPFILE"

  # Downloaded beside the target, so a failed download leaves an existing local dump untouched
  PART_FILE="$RESTORE_FILE.part"
  rm -f "$PART_FILE"
  # --no-decompress: wal-g would otherwise gunzip because of the .gz name
  if [ -n "${WALG_LIBSODIUM_KEY:-}" ]; then
    echo "Decrypting with POSTGRES_RESTORE_LIBSODIUM_KEY"
    if ! wal-g st get --no-decompress "$DUMPFILE" "$PART_FILE"; then
      echo "WARNING: decryption failed, trying as unencrypted legacy dump" >&2
      rm -f "$PART_FILE"
      wal-g st get --no-decrypt --no-decompress "$DUMPFILE" "$PART_FILE" \
        || { rm -f "$PART_FILE"; fail "Failed to download dump file from S3: $WALG_S3_PREFIX/$DUMPFILE"; }
    fi
  else
    wal-g st get --no-decrypt --no-decompress "$DUMPFILE" "$PART_FILE" \
      || { rm -f "$PART_FILE"; fail "Failed to download dump file from S3: $WALG_S3_PREFIX/$DUMPFILE"; }
  fi

  # Without the key wal-g returns ciphertext with exit 0, only the gzip check catches that
  if ! gzip -t "$PART_FILE"; then
    rm -f "$PART_FILE"
    fail "$DUMPFILE is not a gzip file, it is probably encrypted: POSTGRES_RESTORE_LIBSODIUM_KEY is missing or wrong"
  fi
  mv -f "$PART_FILE" "$RESTORE_FILE"
fi

if [ -f "$RESTORE_FILE" ]; then
  echo "Found dump file locally: $RESTORE_FILE"
else
  fail "Dump file not found locally: $RESTORE_FILE"
fi

echo "Restoring dump file: $RESTORE_FILE"
gzip -df "$RESTORE_FILE" || fail "unpacking $RESTORE_FILE failed"
dos2unix "/restore/${DUMPFILE%.gz}" || fail "dos2unix on /restore/${DUMPFILE%.gz} failed"
if ! PGPASSWORD="$POSTGRES_RESTORE_TARGET_PASSWORD" psql -h "$POSTGRES_RESTORE_TARGET_DB_HOST" -p "$POSTGRES_RESTORE_TARGET_DB_PORT" -U "$POSTGRES_RESTORE_TARGET_USER" -d "$POSTGRES_RESTORE_TARGET_DB_NAME" "${PSQL_ERROR_ARGS[@]}" -f "/restore/${DUMPFILE%.gz}"; then
  if [ "$POSTGRES_RESTORE_ON_ERROR_STOP" = true ]; then
    fail "Failed to restore database from dump file: the transaction was rolled back, $POSTGRES_RESTORE_TARGET_DB_NAME is unchanged"
  fi
  fail "Failed to restore database from dump file."
fi
echo "Database successfully restored from dump file: $RESTORE_FILE"
