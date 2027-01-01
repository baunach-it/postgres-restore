---
type: research
title: Funktionsweise von postgres-restore
updated: 2026-12-10
tags: [psql, gzip, s3, restore, wal-g, libsodium]
---

# Funktionsweise — postgres-restore

Restore eines komprimierten SQL-Dumps in eine Ziel-Datenbank. Dump kommt entweder aus
einem lokalen Volume oder aus S3; aus S3 holt ihn WAL-G und entschluesselt ihn bei Bedarf.

## Ablauf

1. **Validierung**: `POSTGRES_RESTORE_DUMPFILE` muss gesetzt sein, `POSTGRES_RESTORE_ON_ERROR_STOP`
   muss `true` (Default) oder `false` sein, sonst Abbruch vor dem Download.
2. **Optional S3-Download**: sind `POSTGRES_RESTORE_AWS_S3_BUCKET` und `_AWS_S3_PATH` gesetzt,
   holt `wal-g st get --no-decompress` die Datei zunaechst nach `/restore/{DUMPFILE}.part`.
   Mit Schluessel wird entschluesselt; scheitert das, folgt ein zweiter Versuch mit
   `--no-decrypt` fuer alte unverschluesselte Dumps. Ohne Schluessel wird immer mit
   `--no-decrypt` geladen.
3. **`gzip -t`** prueft die heruntergeladene Datei. Erst danach wird sie nach
   `/restore/{DUMPFILE}` verschoben; ein fehlgeschlagener Download laesst eine vorhandene lokale
   Datei also unangetastet.
4. **Pruefung**: ob die Dump-Datei lokal vorhanden ist.
5. **`gzip -d`** dekomprimiert die `.sql.gz`-Datei.
6. **`dos2unix`** normalisiert Zeilenumbrueche.
7. **`psql -f`** spielt den Dump in die Ziel-DB ein, per Default mit `-v ON_ERROR_STOP=1
   --single-transaction`.

Das Skript laeuft mit `set -euo pipefail` und endet mit Exit ungleich 0, wenn Download, Pruefung,
Entpacken oder `psql` scheitern.

## Strikter Restore

Ein halber Restore ist wertlos, deshalb bricht `psql` beim ersten SQL-Fehler ab und rollt die
gesamte Transaktion zurueck; die Ziel-DB bleibt unveraendert, die Fehlermeldung sagt das. Die
Ziel-DB muss leer sein: die Dumps enthalten kein `--clean`, vorhandene Tabellen kollidieren.

Neue Dumps aus `postgres-backup` entstehen mit `--no-owner --no-privileges` und laufen strikt
durch, auch wenn die Rollen der Quelle im Ziel fehlen. Alte Dumps enthalten `OWNER TO`- und
`GRANT`-Zeilen; fehlt eine dort genannte Rolle, scheitert der strikte Restore. Nur fuer solche
Dumps gibt es `POSTGRES_RESTORE_ON_ERROR_STOP=false`: dann laeuft `psql` ohne `ON_ERROR_STOP` und
ohne `--single-transaction` (in einer abgebrochenen Transaktion wuerde jede Folgezeile scheitern),
SQL-Fehler werden ausgegeben und uebersprungen, und der Container schreibt eine `WARNING`-Zeile
nach stderr. Ausgabe und Daten danach pruefen.

## Download ueber WAL-G statt AWS CLI

Das WAL-G-Binary (v3.0.7) ist fest im Image, der Download im Dockerfile wird gegen die SHA256
aus `wal-g.sha256` geprueft. Zur Laufzeit wird nichts mehr nachinstalliert; die fruehere
Lazy-Installation der AWS CLI entfaellt. Fuer eine neue WAL-G-Version muss zuerst ihre Zeile in
`wal-g.sha256` ergaenzt werden, sonst scheitert der Build.

Die eigenen Variablen werden wie in `postgres-backup` auf die WAL-G-Variablen abgebildet
(`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION`, `AWS_ENDPOINT`, `WALG_S3_PREFIX`).
`AWS_S3_FORCE_PATH_STYLE` kommt aus `_S3_FORCE_PATH_STYLE`; ist das leer, gilt `true` bei
gesetztem Endpoint und sonst `false`. `--no-decompress` ist noetig, weil WAL-G eine `.gz`-Datei
sonst schon beim Download entpacken wuerde.

## Entschluesselung

`POSTGRES_RESTORE_LIBSODIUM_KEY` muss derselbe Schluessel sein, mit dem `postgres-backup` den
Dump verschluesselt hat (Dump-Schluessel B der Umgebung). Er wird als `WALG_LIBSODIUM_KEY`
exportiert, die Kodierung kommt aus `_LIBSODIUM_KEY_TRANSFORM` (Default `base64`).

Ohne Schluessel oder mit falschem Schluessel liefert `wal-g st get` stillschweigend den Chiffretext
mit Exit 0 (bzw. faellt auf `--no-decrypt` zurueck). Deshalb prueft `gzip -t` jede heruntergeladene
Datei: Chiffretext ist kein gueltiges gzip, der Container bricht vor `psql` ab und die Ziel-DB bleibt
unveraendert. Alte unverschluesselte Dumps bleiben auch mit gesetztem Schluessel lesbar.
Dumps aus dem lokalen Volume `/restore` werden nie entschluesselt.

## Ziel-DB (Pflicht)

`POSTGRES_RESTORE_TARGET_DB_HOST`, `_DB_PORT`, `_USER`, `_PASSWORD`, `_DB_NAME`,
`_DUMPFILE` (Dateiname relativ zum Volume bzw. S3-Pfad).

Optional `POSTGRES_RESTORE_ON_ERROR_STOP` (`true`/`false`, Default `true`).

## S3-Download (optional)

`POSTGRES_RESTORE_AWS_ACCESS_KEY_ID`, `_AWS_SECRET_ACCESS_KEY`, `_AWS_DEFAULT_REGION`,
`_AWS_S3_BUCKET`, `_AWS_S3_PATH`, `_S3_ENDPOINT`, `_S3_FORCE_PATH_STYLE`,
`_LIBSODIUM_KEY`, `_LIBSODIUM_KEY_TRANSFORM`

`_AWS_CLI_VERSION` wird ignoriert; ist sie gesetzt, gibt der Container eine Warnung aus.

## Test

Getestet wird zusammen mit `postgres-backup`: dort baut `./dev test` beide Images und prueft
Roundtrip, Altbestand mit Schluessel, Abbruch ohne bzw. mit falschem Schluessel, Abbruch und
Rollback bei SQL-Fehler, Altbestand mit fehlender Owner-Rolle (strikt scheitert, mit
`POSTGRES_RESTORE_ON_ERROR_STOP=false` laeuft er durch) und ungueltigen Schalterwert.

## Volume

`/restore` — lokaler Pfad fuer Dump-Dateien.

## Bezug

- Workspace: `../../../../../.docs/project/research/docker/postgres/env-var-conventions.md`,
  `../../../../../.docs/project/research/docker/postgres/pg-dump-vs-wal-g.md`,
  `../../../../../.docs/project/decisions/docker/postgres/2026-12-10-backup-encryption-with-libsodium.md`
- Schwesterimage: `postgres-backup` (erzeugt die `.sql.gz` Dateien)
- Doku-Output: `../../../../../docs/src/content/docs/projekte/docker-images/Postgres-Restore/uebersicht.md`
