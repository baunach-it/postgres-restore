# Docker Image to Restore Postgres databases
This image is based on a standard postgres image and supports restoring from dumps in S3 compatible storage using [WAL-G](https://github.com/wal-g/wal-g) (`wal-g st get`).
WAL-G is part of the image; its download is verified against a pinned SHA256 from `wal-g.sha256` during the build. Nothing is installed at container start.
The download only happens when `POSTGRES_RESTORE_AWS_S3_BUCKET` and `POSTGRES_RESTORE_AWS_S3_PATH` are set; otherwise the dump is read from `/restore`.
The container exits non-zero with a message on stderr if the download, the gzip check, unpacking or `psql` fails.

The target database must be empty: dumps contain no `DROP` statements (no `--clean`), so existing tables collide with the dump. `psql` runs with `ON_ERROR_STOP=1` and `--single-transaction`: the first SQL error aborts the restore, the whole transaction is rolled back and the target database stays unchanged.

[Dockerfile](https://github.com/baunach-it/postgres-restore/blob/main/Dockerfile)

## Usage
Create a .env file in the desired location
```bash
POSTGRES_RESTORE_TARGET_DB_HOST=localhost
POSTGRES_RESTORE_TARGET_DB_PORT=5432
POSTGRES_RESTORE_TARGET_USER=postgres
POSTGRES_RESTORE_TARGET_PASSWORD=mypassword
POSTGRES_RESTORE_TARGET_DB_NAME=target_db

//if s3 should be used, add these vars:
POSTGRES_RESTORE_AWS_ACCESS_KEY_ID=
POSTGRES_RESTORE_AWS_SECRET_ACCESS_KEY=
POSTGRES_RESTORE_AWS_DEFAULT_REGION=
POSTGRES_RESTORE_AWS_S3_BUCKET=
POSTGRES_RESTORE_AWS_S3_PATH=

// if custom s3 endpoint needed, set:
POSTGRES_RESTORE_S3_ENDPOINT=
// path-style addressing, default: true with a custom endpoint, otherwise false
POSTGRES_RESTORE_S3_FORCE_PATH_STYLE=

// if the dump was encrypted by postgres-backup, set the same key (see Encryption):
POSTGRES_RESTORE_LIBSODIUM_KEY=
// how the key is encoded, default: base64
POSTGRES_RESTORE_LIBSODIUM_KEY_TRANSFORM=

POSTGRES_RESTORE_DUMPFILE=

// stop at the first SQL error and roll back, default: true (see Legacy dumps)
POSTGRES_RESTORE_ON_ERROR_STOP=
```
then reference the .env file when running the container and use the `latest` postgres version or use a specific one like `18.0`
```bash
docker run --rm --env-file .env -e POSTGRES_RESTORE_DUMPFILE=dump.sql.gz -v /desired/backup/path:/restore --network desired-network baunach/postgres-restore:latest
```

`POSTGRES_RESTORE_AWS_CLI_VERSION` is no longer used; if set, the container prints a warning and ignores it.

## Encryption
Dumps uploaded by [postgres-backup](https://github.com/baunach-it/postgres-backup) with `POSTGRES_BACKUP_LIBSODIUM_KEY` are encrypted with libsodium. Set `POSTGRES_RESTORE_LIBSODIUM_KEY` to the same key (generated with `openssl rand -base64 32`) to decrypt them during the download.

- With a key, a dump that cannot be decrypted is read again as an unencrypted legacy dump, so existing unencrypted dumps stay readable.
- Without the key, or with a wrong one, an encrypted dump cannot be restored: the downloaded file is not a valid gzip, the container stops before `psql` and leaves the target database untouched.
- Local dumps in `/restore` are never decrypted; encryption only applies to the bucket.

## Legacy dumps
Dumps from postgres-backup are written without owners and privileges (`--no-owner --no-privileges`), so they restore strictly into a target that lacks the roles of the source. Older dumps still contain `OWNER TO` and `GRANT` lines; if a role they name does not exist in the target, the strict restore fails.

For such a dump only, set `POSTGRES_RESTORE_ON_ERROR_STOP=false`: `psql` then runs without `ON_ERROR_STOP` and without a single transaction, prints SQL errors and continues. The container prints a warning on stderr, because any other error is skipped as well and the restore may be incomplete. Check the output and the restored data. Values other than `true` and `false` stop the container before the download.

To use a new WAL-G version, add its SHA256 to `wal-g.sha256`; otherwise the build fails.

## License
The Dockerfile and scripts in this repository are licensed under [MIT-0](LICENSE).

The image contains third-party software that is subject to its own licenses, including:
- PostgreSQL from the official `postgres` base image: PostgreSQL License
- Debian packages of the base image and those installed by the Dockerfile (`ca-certificates`, `dos2unix`, `gzip`, `curl`): their respective licenses
- WAL-G, downloaded from its GitHub releases during the build: Apache-2.0
