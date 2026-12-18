#!/bin/bash
# Run only against a disposable, socket-only MAMP MySQL instance.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(mktemp -d /tmp/mms-db.XXXXXXXX)"
export HOME="$root" TMPDIR="$root"
branch="${1:-80}"
case "$branch" in 57|80) ;; *) exit 2 ;; esac
base="/Applications/MAMP/Library/bin/mysql$branch"
socket="$root/mysql.sock"
pid=""
cleanup() {
    if [[ -n "$pid" ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" || true
    fi
    rm -rf "$root"
}
trap cleanup EXIT
args=(--no-defaults "--basedir=$base" "--datadir=$root/db" "--log-error=$root/error.log" "--secure-file-priv=$root")
"$base/bin/mysqld" "${args[@]}" --initialize-insecure || { cat "$root/error.log"; exit 1; }
"$base/bin/mysqld" "${args[@]}" --skip-networking --loose-mysqlx=OFF --socket="$socket" --pid-file="$root/server.pid" &
pid=$!
sql() { "$base/bin/mysql" --no-defaults --default-character-set=utf8mb4 --protocol=SOCKET --socket="$socket" -uroot -BN -e "$1"; }
for ((i=0;i<100;i++)); do
    if sql 'SELECT 1' >/dev/null 2>&1; then break; fi
    sleep .2
done
uuid="$(sql 'SELECT @@server_uuid')" || { cat "$root/error.log"; exit 1; }
run() { /bin/bash Sources/MAMPMediaSetup/Resources/database.sh "$1" local socket "$socket" root auto "${@:2}" <<< ""; }
sql 'CREATE DATABASE src; CREATE TABLE src.t(id int); INSERT INTO src.t VALUES(42); CREATE DATABASE dest; CREATE TABLE dest.original(id int); INSERT INTO dest.original VALUES(7)'
sql 'USE src; CREATE VIEW visible AS SELECT id FROM t; CREATE TRIGGER bump BEFORE INSERT ON t FOR EACH ROW SET NEW.id=NEW.id+1;'
run catalog > "$root/catalog"
grep -q "$uuid" "$root/catalog"
for edition in mamp pro; do
    if bash Sources/MAMPMediaSetup/Resources/database.sh catalog "$edition" socket "$socket" root auto \
        <<< "" > "$root/wrong-edition" 2>&1; then exit 1; fi
    grep -Eq 'Choose the matching edition|7.0 or later is required' "$root/wrong-edition"
done
if run restore dest - - schema src sync replace 00000000-0000-0000-0000-000000000000 > "$root/stale" 2>&1; then exit 1; fi
grep -q 'server changed' "$root/stale"
[[ "$(sql 'SELECT id FROM dest.original')" == 7 ]]
sql 'CREATE DATABASE dést; CREATE TABLE dést.unrelated(id int); INSERT INTO dést.unrelated VALUES(21)'
touch "$root/export.sql"
run export src "$uuid" "$root/export.sql"
gzip "$root/export.sql"
expected=100
if [[ "$(sql 'SELECT @@log_bin AND NOT @@log_bin_trust_function_creators')" == 1 ]]; then
    # MySQL 8 can forbid scoped accounts from creating triggers. Keep its policy intact.
    if run restore dest - - file "$root/export.sql.gz" restore replace "$uuid" > "$root/rejected" 2>&1; then exit 1; fi
    grep -q 'ERROR 1419' "$root/rejected"
    [[ "$(sql 'SELECT id FROM dest.original')" == 7 ]]
    sql 'DROP TRIGGER src.bump'
    touch "$root/export.sql"
    run export src "$uuid" "$root/export.sql"
    gzip -f "$root/export.sql"
    expected=99
fi
run restore dest - - file "$root/export.sql.gz" restore replace "$uuid"
[[ "$(sql 'SELECT id FROM dést.unrelated')" == 21 ]]
[[ "$(sql 'SELECT id FROM dest.visible')" == 42 ]]
sql 'INSERT INTO dest.t VALUES (99)'
[[ "$(sql 'SELECT MAX(id) FROM dest.visible')" == "$expected" ]]
point="$(/bin/bash Sources/MAMPMediaSetup/Resources/database.sh history | cut -f1)"
run revert "$point"
[[ "$(sql 'SELECT id FROM dest.original')" == 7 ]]
echo '-- no objects' > "$root/empty.sql"
if run restore dest - - file "$root/empty.sql" restore replace "$uuid"; then exit 1; fi
[[ "$(sql 'SELECT id FROM dest.original')" == 7 ]]
# Both imports succeed but produce different tables. The original must be recovered.
accounts="$(sql "SELECT COUNT(*) FROM mysql.user WHERE User LIKE 'mms_load_%'")"
cat > "$root/divergent.sql" <<'SQL'
SET @ddl = IF(DATABASE() = 'dest', 'CREATE TABLE wrong_table(id int)', 'CREATE TABLE expected_table(id int)');
PREPARE ddl FROM @ddl;
EXECUTE ddl;
DEALLOCATE PREPARE ddl;
SQL
if run restore dest - - file "$root/divergent.sql" restore replace "$uuid" > "$root/result" 2>&1; then exit 1; fi
grep -q 'previous destination was restored' "$root/result" || { cat "$root/result"; exit 1; }
[[ "$(sql 'SELECT id FROM dest.original')" == 7 ]]
[[ "$(sql "SELECT COUNT(*) FROM mysql.user WHERE User LIKE 'mms_load_%'")" == "$accounts" ]]
# Cancel after the real import starts. A scoped user must still be able to
# authenticate with its original password and read the previous destination.
sql "CREATE USER 'fixture_reader'@'localhost' IDENTIFIED BY 'test-only-MySQL-83'; GRANT SELECT ON dest.* TO 'fixture_reader'@'localhost'"
printf '[client]\nuser=fixture_reader\npassword=test-only-MySQL-83\n' > "$root/reader.cnf"
cat > "$root/cancel.sql" <<'SQL'
CREATE TABLE incoming(id int);
INSERT INTO incoming VALUES (123);
SELECT SLEEP(IF(DATABASE() LIKE 'mamp_restore_internal_%', 0, 2));
SQL
for target in dest newdb; do
    mode=new
    if [[ "$target" == dest ]]; then mode=replace; fi
    decision="$root/decision-$target"
    MMS_TRANSFER_DECISION="$decision" run restore "$target" - - file "$root/cancel.sql" restore "$mode" "$uuid" > "$root/canceled" 2>&1 &
    operation=$!
    for ((i=0;i<300;i++)); do
        if [[ "$(sql "SELECT id FROM $target.incoming" 2>/dev/null || true)" == 123 ]]; then break; fi
        kill -0 "$operation" 2>/dev/null || { cat "$root/canceled"; exit 1; }
        sleep .05
    done
    [[ "$i" -lt 300 ]]
    mkdir "$decision"
    result=0
    wait "$operation" || result=$?
    [[ "$result" == 125 ]] || { cat "$root/canceled"; exit 1; }
    grep -q 'previous destination was restored' "$root/canceled"
    [[ "$("$base/bin/mysql" --defaults-file="$root/reader.cnf" --protocol=SOCKET --socket="$socket" -BN -e 'SELECT id FROM dest.original')" == 7 ]]
    [[ "$(sql "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='newdb'")" == 0 ]]
    [[ "$(sql "SELECT COUNT(*) FROM mysql.user WHERE User LIKE 'mms_load_%'")" == "$accounts" ]]
done
echo 'Verified cancellation and original MySQL login after destination writes'
mkdir "$root/early"
result=0
MMS_TRANSFER_DECISION="$root/early" run restore copy_db - - schema src sync new "$uuid" > "$root/early.log" 2>&1 || result=$?
[[ "$result" == 125 ]]
[[ "$(sql "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='copy_db'")" == 0 ]]
MMS_TRANSFER_DECISION="$root/commit" run restore copy_db - - schema src sync new "$uuid"
[[ -d "$root/commit" ]]
[[ "$(sql 'SELECT id FROM copy_db.t')" == 42 ]]
[[ "$(sql 'SELECT id FROM copy_db.visible')" == 42 ]]
[[ "$(sql "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME LIKE 'mamp_restore_internal_%'")" == 0 ]]
echo 'Database integration passed'
