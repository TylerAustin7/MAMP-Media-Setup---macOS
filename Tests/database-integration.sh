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
# A separate schema can prevent MySQL from dropping only some of the
# destination's tables. Reject the operation before touching either schema.
sql 'ALTER TABLE dest.original ADD PRIMARY KEY (id);
     CREATE TABLE dest.child (id INT, FOREIGN KEY (id) REFERENCES dest.original(id));
     INSERT INTO dest.child VALUES (7);
     CREATE TABLE dést.dependent (id INT, FOREIGN KEY (id) REFERENCES dest.original(id));
     INSERT INTO dést.dependent VALUES (7)'
if run restore dest - - file "$root/export.sql.gz" restore replace "$uuid" > "$root/referenced" 2>&1; then exit 1; fi
grep -q 'foreign key referencing' "$root/referenced"
[[ "$(sql 'SELECT id FROM dest.child')" == 7 && "$(sql 'SELECT id FROM dést.dependent')" == 7 ]]
[[ -z "$(bash Sources/MAMPMediaSetup/Resources/database.sh history)" ]]
sql 'DROP TABLE dést.dependent'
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
record="$(/bin/bash Sources/MAMPMediaSetup/Resources/database.sh history)"
point="${record%%$'\t'*}"
backup="$HOME/Library/Application Support/MAMP Media Setup/Database Backups/$point"
printf '%s\n' "${record/dest/src}" > "$backup/snapshot.tsv"
if run revert "$point" "$record" > "$root/changed" 2>&1; then exit 1; fi
grep -q 'changed after selection' "$root/changed"
printf '%s\n' "$record" > "$backup/snapshot.tsv"
mv "$backup/database.sql" "$backup/original.sql"
echo 'SELECT 1;' > "$backup/database.sql"
if run revert "$point" "$record" > "$root/damaged" 2>&1; then exit 1; fi
grep -q 'integrity check' "$root/damaged"
[[ "$(sql 'SELECT MAX(id) FROM dest.visible')" == "$expected" ]]
[[ "$(sql 'SELECT id FROM src.t')" == 42 ]]
mv "$backup/original.sql" "$backup/database.sql"
sql 'ALTER TABLE dest.t ADD PRIMARY KEY (id);
     CREATE TABLE dést.dependent (id INT, FOREIGN KEY (id) REFERENCES dest.t(id));
     INSERT INTO dést.dependent VALUES (42)'
if run revert "$point" "$record" > "$root/blocked-revert" 2>&1; then exit 1; fi
grep -q 'foreign key referencing' "$root/blocked-revert"
[[ "$(sql 'SELECT id FROM dést.dependent')" == 42 && "$(sql 'SELECT MAX(id) FROM dest.visible')" == "$expected" ]]
sql 'DROP TABLE dést.dependent'
run revert "$point" "$record"
[[ "$(sql 'SELECT id FROM dest.original')" == 7 ]]
[[ "$(sql 'SELECT id FROM dest.child')" == 7 ]]
echo 'Verified cross-database foreign key protection and same-database recovery'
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
    bash Sources/MAMPMediaSetup/Resources/database.sh history > "$root/before-cancel"
    MMS_TRANSFER_DECISION="$decision" run restore "$target" - - file "$root/cancel.sql" restore "$mode" "$uuid" > "$root/canceled" 2>&1 &
    operation=$!
    for ((i=0;i<300;i++)); do
        if [[ "$(sql "SELECT id FROM $target.incoming" 2>/dev/null || true)" == 123 ]]; then break; fi
        kill -0 "$operation" 2>/dev/null || { cat "$root/canceled"; exit 1; }
        sleep .05
    done
    [[ "$i" -lt 300 ]]
    # Simulate a history edit after replacement starts. Cancellation must
    # still recover the original bytes, or the original absence of a schema.
    new_record="$(bash Sources/MAMPMediaSetup/Resources/database.sh history | grep -Fvx -f "$root/before-cancel")"
    [[ -n "$new_record" && "$new_record" != *$'\n'* ]]
    saved="$HOME/Library/Application Support/MAMP Media Setup/Database Backups/${new_record%%$'\t'*}"
    [[ -f "$saved/snapshot.tsv" ]]
    printf '%s\n' '-- damaged history copy' > "$saved/database.sql"
    mkdir "$decision"
    result=0
    wait "$operation" || result=$?
    [[ "$result" == 125 ]] || { cat "$root/canceled"; exit 1; }
    grep -q 'previous destination was restored' "$root/canceled"
    [[ "$("$base/bin/mysql" --defaults-file="$root/reader.cnf" --protocol=SOCKET --socket="$socket" -BN -e 'SELECT id FROM dest.original')" == 7 ]]
    [[ "$(sql "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='newdb'")" == 0 ]]
    [[ "$(sql "SELECT COUNT(*) FROM mysql.user WHERE User LIKE 'mms_load_%'")" == "$accounts" ]]
done
echo 'Verified cancellation and original MySQL login after destination writes and history edits'
# A long literal must not hide subsequent schema references. A table with
# the same name as its schema must keep its original name in a view.
cat > "$root/large.sql" <<'SQL'
USE `blog`;
CREATE TABLE `blog`.`blog` (id INT, body LONGTEXT);
SQL
perl -e 'print "INSERT INTO \x60blog\x60.\x60blog\x60 VALUES (1, \x27", "X\\n" x 70000, "\x27);\n"' >> "$root/large.sql"
cat >> "$root/large.sql" <<'SQL'
INSERT INTO `blog`.`blog` VALUES (2, 'keep `blog`.`blog` and ''quotes''');
CREATE VIEW `blog`.`summary` AS SELECT `blog`.`blog`.`id` FROM `blog`.`blog`;
SQL
run restore migrated - - file "$root/large.sql" restore new "$uuid"
[[ "$(sql 'SELECT LENGTH(body) FROM migrated.blog WHERE id=1')" == 140000 ]]
[[ "$(sql 'SELECT body FROM migrated.blog WHERE id=2')" == "keep \`blog\`.\`blog\` and 'quotes'" ]]
[[ "$(sql 'SELECT SUM(id) FROM migrated.summary')" == 3 ]]
printf "CREATE TABLE partial(id int);\nINSERT INTO partial VALUES ('broken" > "$root/truncated.sql"
if run restore dest - - file "$root/truncated.sql" restore replace "$uuid" > "$root/truncated.log" 2>&1; then exit 1; fi
grep -q 'ended inside a quoted value' "$root/truncated.log"
[[ "$(sql 'SELECT id FROM dest.original')" == 7 ]]
cat > "$root/numeric.sql" <<'SQL'
USE `1`;
CREATE TABLE `1`.amounts (amount DECIMAL(8,2), note VARCHAR(60));
INSERT INTO `1`.amounts VALUES (1.23, '1.23 and `1`.amounts'), (-1.50, 'second');
SQL
run restore numbers - - file "$root/numeric.sql" restore new "$uuid"
[[ "$(sql 'SELECT SUM(amount) FROM numbers.amounts')" == -0.27 ]]
[[ "$(sql 'SELECT note FROM numbers.amounts WHERE amount=1.23')" == '1.23 and `1`.amounts' ]]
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
