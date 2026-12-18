#!/bin/bash
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=en_US.UTF-8

action="${1:-}"
[[ $# -gt 0 ]] || exit 2
shift
resources="$(cd "$(dirname "$0")" && pwd)"
source "$resources/mamp-installation.sh"
store="$HOME/Library/Application Support/MAMP Media Setup/Database Backups"
say() { printf '%s\n' "$*"; }
fail() { say "$*" >&2; exit 1; }

if [[ "$action" == history || "$action" == restore || "$action" == revert ]]; then
    [[ ! -L "$store" && ! -L "${store%/*}" ]] || fail "Choose a regular folder for database restore points."
fi
if [[ "$action" == history ]]; then
    if [[ -d "$store" ]]; then
        for manifest in "$store"/*/snapshot.tsv; do
            folder="${manifest%/*}"
            [[ -O "$folder" && ! -L "$folder" && -f "$manifest" && -O "$manifest" && ! -L "$manifest" ]] || continue
            IFS= read -r record < "$manifest" || continue
            [[ "${record%%$'\t'*}" == "${folder##*/}" ]] || continue
            printf '%s\n' "$record"
        done
    fi
    exit 0
fi
case "$action" in catalog|restore|revert|export) ;; *) fail "Unknown database operation." ;; esac
require_mamp_edition "${1:-}" || exit 1
if [[ "$action" != catalog && "$action" != export && "${MAMP_MEDIA_DATABASE_LOCKED:-}" != yes ]]; then
    /bin/mkdir -p "$store"
    [[ -O "$store" && ! -L "$store" ]] || fail "The backup folder is not owned by this account."
    /bin/chmod 700 "$store"
    if [[ -L "$store/operation.lock" ]]; then fail "The database operation lock is invalid."; fi
    exec /usr/bin/lockf -k -t 0 "$store/operation.lock" /usr/bin/env MAMP_MEDIA_DATABASE_LOCKED=yes /bin/bash "$0" "$action" "$@"
fi

[[ $# -ge 5 ]] || fail "Choose a local connection."
edition="$1"
transport="$2"
endpoint="$3"
username="$4"
client_version="$5"
shift 5
case "$edition" in mamp|pro|local) ;; *) fail "Choose a local MAMP connection." ;; esac
case "$client_version" in auto|80|57) ;; *) fail "Choose a bundled MySQL client." ;; esac
client_dir="/Applications/MAMP/Library/bin/mysql$client_version/bin"
if [[ "$client_version" == auto ]]; then
    client_dir=/Applications/MAMP/Library/bin/mysql80/bin
    if [[ ! -x "$client_dir/mysql" || ! -x "$client_dir/mysqldump" ]]; then
        client_dir=/Applications/MAMP/Library/bin/mysql57/bin
    fi
fi
[[ -x "$client_dir/mysql" && -x "$client_dir/mysqldump" ]] || fail "MAMP’s MySQL client and mysqldump tools could not be found."
[[ -n "$username" && "$username" != *$'\n'* && "$username" != *$'\r'* ]] || fail "Enter a MySQL username."

case "$transport" in
    socket)
        [[ "$endpoint" == /* && -S "$endpoint" ]] || fail "Start MySQL in MAMP or MAMP PRO, then check the socket path."
        connection=(--protocol=SOCKET "--socket=$endpoint")
        account_host=localhost
        ;;
    tcp)
        [[ "$endpoint" =~ ^[0-9]{1,5}$ ]] && (( 10#$endpoint > 0 && 10#$endpoint <= 65535 )) || fail "Enter a local TCP port from 1 to 65535."
        connection=(--protocol=TCP --host=127.0.0.1 "--port=$endpoint")
        account_host=127.0.0.1
        ;;
    *) fail "Choose a socket or local TCP connection." ;;
esac

work="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/mamp-db.XXXXXXXX")"
export MYSQL_TEST_LOGIN_FILE="$work/no-login-file"
unset MYSQL_PWD MYSQL_GROUP_SUFFIX MYSQL_HOME
scratch=""
scratch_user=""
active_user=""
load_started=no
pending_snapshot=""
cleanup() {
    local status=$?
    trap - EXIT
    if [[ -n "$scratch" ]]; then
        query "DROP DATABASE IF EXISTS $(identifier "$scratch")" >/dev/null 2>&1 ||
            say "The temporary staging database $scratch needs cleanup."
    fi
    if [[ -n "$scratch_user" ]]; then
        query "DROP USER IF EXISTS '$scratch_user'@'$account_host'" >/dev/null 2>&1 ||
            say "The temporary import account $scratch_user needs cleanup."
    fi
    if [[ -n "$active_user" && "$load_started" == no ]]; then
        if query "DROP USER IF EXISTS '$active_user'@'$account_host'" >/dev/null 2>&1; then active_user=""; fi
    fi
    if [[ -n "$active_user" ]]; then
        query "ALTER USER '$active_user'@'$account_host' ACCOUNT LOCK" >/dev/null 2>&1 ||
            say "Lock the scoped import account $active_user in MySQL."
    fi
    if [[ -n "$pending_snapshot" && ! -f "$pending_snapshot/snapshot.tsv" ]]; then
        /bin/rm -rf "$pending_snapshot"
    fi
    /bin/rm -rf "$work"
    exit "$status"
}
trap cleanup EXIT

options_file() {
    local destination="$1" secret="$2"
    secret="${secret//\\/\\\\}"
    secret="${secret//\"/\\\"}"
    printf '[client]\npassword="%s"\n' "$secret" > "$destination"
}
IFS= read -r password || fail "The MySQL credentials could not be read."
options_file "$work/admin.cnf" "$password"
unset password

mysql_command() {
    local credentials="$1" user="$2"
    shift 2
    "$client_dir/mysql" "--defaults-file=$credentials" "${connection[@]}" "--user=$user" \
        --batch --skip-column-names --raw --connect-timeout=8 --default-character-set=utf8mb4 \
        --binary-mode --skip-reconnect --local-infile=0 "$@"
}
query() { mysql_command "$work/admin.cnf" "$username" "--execute=$1" </dev/null; }
identifier() {
    local name="$1"
    name="${name//\`/\`\`}"
    printf '\x60%s\x60' "$name"
}
hex() { printf '%s' "$1" | /usr/bin/xxd -p -c 4096; }

server="$(query 'SELECT @@server_uuid, @@version, @@lower_case_table_names, @@datadir')" || fail "Could not connect to local MySQL with these settings."
IFS=$'\t' read -r server_uuid server_version lower_case_names datadir <<< "$server"
[[ "$server_uuid" =~ ^[a-fA-F0-9-]{36}$ && "$lower_case_names" =~ ^[012]$ && -n "$datadir" ]] || fail "Could not identify the connected MySQL server."
case "$edition:$datadir" in
    mamp:/Applications/MAMP/db/*|pro:"/Library/Application Support/appsolute/MAMP PRO/db/"*|local:*) ;;
    *)
        fail "The connection reached $datadir. Choose the matching edition, or Local MySQL for a custom data directory."
        ;;
esac

if [[ "$action" == catalog ]]; then
    printf 'server\t%s\t%s\t%s\t%s\n' "$server_uuid" "$server_version" "$datadir" "$lower_case_names"
    query "SELECT CONCAT_WS(CHAR(9), 'schema', SCHEMA_NAME, DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME) FROM information_schema.SCHEMATA ORDER BY SCHEMA_NAME"
    query "SELECT CONCAT_WS(CHAR(9), 'collation', CHARACTER_SET_NAME, COLLATION_NAME) FROM information_schema.COLLATIONS ORDER BY CHARACTER_SET_NAME, COLLATION_NAME"
    exit 0
fi

validate_name() {
    local name="$1"
    [[ -n "$name" && "$name" != *$'\t'* && "$name" != *$'\n'* &&
        "$name" != *$'\r'* && "$name" != *\\* && "$name" != *[./]* ]] ||
        fail "Enter a valid MySQL database name without slashes, periods, or control characters."
    printf '%s' "$name" | /usr/bin/perl -MEncode -0777 -ne '
        my $name=Encode::decode("UTF-8", $_, Encode::FB_CROAK);
        exit(length($name) <= 64 && $name !~ /\p{Cc}|\s\z/ && $name !~ /[^\x{0000}-\x{ffff}]/ ? 0 : 1)
    ' || fail "Use a database name of at most 64 characters with no trailing space."
    case "$(printf '%s' "$name" | /usr/bin/tr '[:upper:]' '[:lower:]')" in
        mysql|sys|information_schema|performance_schema|ndbinfo|mamp_restore_internal_*)
            fail "Choose an application database as the destination." ;;
    esac
}

schema_info() {
    local schema="SCHEMA_NAME" input="CONVERT(UNHEX('$(hex "$1")') USING utf8mb4)"
    if [[ "$lower_case_names" != 0 ]]; then
        schema="LOWER($schema)"
        input="LOWER($input)"
    fi
    query "SELECT SCHEMA_NAME, DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME FROM information_schema.SCHEMATA WHERE BINARY $schema = BINARY $input"
}

validate_defaults() {
    local cs="$1" co="$2"
    [[ "$cs" == - || "$cs" =~ ^[A-Za-z0-9_]+$ ]] && [[ "$co" == - || "$co" =~ ^[A-Za-z0-9_]+$ ]] ||
        fail "Choose a character set and collation advertised by the server."
    if [[ "$cs" != - && "$(query "SELECT COUNT(*) FROM information_schema.CHARACTER_SETS WHERE CHARACTER_SET_NAME='$cs'")" != 1 ]]; then
        fail "The selected character set is unavailable."
    fi
    if [[ "$co" != - ]]; then
        local actual
        actual="$(query "SELECT CHARACTER_SET_NAME FROM information_schema.COLLATIONS WHERE COLLATION_NAME='$co'")"
        [[ -n "$actual" && ( "$cs" == - || "$cs" == "$actual" ) ]] || fail "The collation does not match the selected character set."
    fi
}

create_database() {
    local name="$1" cs="$2" co="$3" statement
    statement="CREATE DATABASE $(identifier "$name")"
    if [[ "$cs" != - ]]; then statement="$statement CHARACTER SET $cs"; fi
    if [[ "$co" != - ]]; then statement="$statement COLLATE $co"; fi
    query "$statement"
}

dump_database() {
    local schema="$1" file="$2"
    local arguments=(--quick --no-tablespaces --set-gtid-purged=OFF --hex-blob --routines --events --triggers --lock-tables)
    if [[ "$client_dir" == */mysql80/bin ]]; then arguments+=(--column-statistics=0); fi
    if [[ "${3:-}" == with-database ]]; then arguments+=(--databases); fi
    "$client_dir/mysqldump" "--defaults-file=$work/admin.cnf" "${connection[@]}" "--user=$username" \
        --default-character-set=utf8mb4 "${arguments[@]}" -- "$schema" > "$file" || return
    [[ -s "$file" ]]
}

if [[ "$action" == export ]]; then
    [[ $# -eq 3 && "$2" == "$server_uuid" ]] || fail "The source server changed since it was selected."
    validate_name "$1"
    [[ -n "$(schema_info "$1")" ]] || fail "The source database is no longer available."
    [[ "$3" == /* && -f "$3" && -O "$3" && ! -L "$3" && ! -s "$3" ]] ||
        fail "The temporary export file is invalid."
    dump_database "$1" "$3" with-database || fail "The source database could not be exported."
    say "Exported $1."
    exit 0
fi

checksum() {
    local sum
    sum="$(/usr/bin/shasum -a 256 "$1")" || return
    printf '%s\n' "${sum%% *}"
}

snapshot() {
    local schema="$1" kind="$2" info="$3" name cs=- co=- digest=- state=absent id created
    id="$(/usr/bin/uuidgen | /usr/bin/tr '[:upper:]' '[:lower:]')"
    created="$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')"
    pending_snapshot="$store/$id"
    /bin/mkdir "$pending_snapshot"
    # The visible revert point can be moved or edited while MySQL is writing.
    # Keep an independent copy for this operation, including during a revert.
    /bin/mkdir "$work/recovery"
    if [[ -n "$info" ]]; then
        IFS=$'\t' read -r name cs co <<< "$info"
        say "Backing up $schema before making changes."
        dump_database "$schema" "$work/recovery/database.sql" || fail "The backup failed. The destination has not been changed."
        digest="$(checksum "$work/recovery/database.sql")"
        [[ "$digest" =~ ^[a-f0-9]{64}$ ]] || fail "The backup could not be verified."
        /bin/cp -c "$work/recovery/database.sql" "$pending_snapshot/database.sql" ||
            fail "Could not save the restore point. The destination has not been changed."
        verify_snapshot_payload "$pending_snapshot" present "$digest"
        state=present
    fi
    printf -v snapshot_record '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$id" "$server_uuid" "$schema" "$state" "$cs" "$co" "$created" "$kind" "$digest"
    printf '%s\n' "$snapshot_record" > "$pending_snapshot/snapshot.partial"
    /bin/mv "$pending_snapshot/snapshot.partial" "$pending_snapshot/snapshot.tsv"
    snapshot_folder="$pending_snapshot"
    pending_snapshot=""
    say "Revert point saved for $schema."
}

use_scoped_account() {
    local schema="$1" generated="$2" credentials="$3" password wild mode
    password="$(/usr/bin/openssl rand -hex 32)" || return
    options_file "$credentials" "$password"
    wild="$schema"
    mode="$(query "SHOW VARIABLES LIKE 'mandatory_roles'")" || return
    if [[ -n "$mode" && "$mode" != $'mandatory_roles\t' ]]; then
        fail "This server assigns mandatory roles. The app cannot safely limit an import account to one database."
    fi
    mode="$(query "SHOW VARIABLES LIKE 'partial_revokes'")" || return
    if [[ "$mode" != *$'\tON' ]]; then
        wild="${wild//_/\\_}"
        wild="${wild//%/\\%}"
    fi
    # Schema-level grants only. Escape the wildcard syntax used by GRANT.
    query "CREATE USER '$generated'@'$account_host' IDENTIFIED BY '$password'" || return
    case "$generated" in
        mms_stage_*) scratch_user="$generated" ;;
        mms_load_*) active_user="$generated" ;;
    esac
    query "GRANT ALL PRIVILEGES ON $(identifier "$wild").* TO '$generated'@'$account_host'"
}

import_scoped() {
    local schema="$1" hint="$2" file="$3" user="$4" credentials="$5"
    local import_flags=("--database=$schema" "--default-character-set=$input_encoding")
    if [[ "$input_packet" != default ]]; then import_flags+=("--max-allowed-packet=${input_packet}M"); fi
    if [[ "$input_fk" == skip ]]; then import_flags+=("--init-command=SET SESSION FOREIGN_KEY_CHECKS=0"); fi
    if [[ "$file" == *.sql.gz ]]; then
        /usr/bin/gzip -dc -- "$file" |
            /usr/bin/perl "$resources/normalize-dump.pl" "$hint" "$schema" - |
            mysql_command "$credentials" "$user" "${import_flags[@]}" >/dev/null
    else
        /usr/bin/perl "$resources/normalize-dump.pl" "$hint" "$schema" "$file" |
            mysql_command "$credentials" "$user" "${import_flags[@]}" >/dev/null
    fi
}

import_snapshot() {
    local schema="$1" state="$2" cs="$3" co="$4" folder="$5"
    if [[ "$state" == present ]]; then
        # Open the saved dump before altering the destination.
        {
            query "DROP DATABASE IF EXISTS $(identifier "$schema")" || return
            create_database "$schema" "$cs" "$co" || return
            mysql_command "$work/admin.cnf" "$username" "--database=$schema" >/dev/null || return
        } < "$folder/database.sql"
    else
        query "DROP DATABASE IF EXISTS $(identifier "$schema")"
    fi
}

check_external_references() {
    # DROP DATABASE can fail partway through on older MySQL releases.
    # Compare names with the server's case rules, without folding accents.
    local referenced=REFERENCED_TABLE_SCHEMA owner=TABLE_SCHEMA found
    local name="CONVERT(UNHEX('$(hex "$1")') USING utf8mb4)"
    if [[ "$lower_case_names" != 0 ]]; then
        referenced="LOWER($referenced)"
        owner="LOWER($owner)"
        name="LOWER($name)"
    fi
    found="$(query "SELECT EXISTS(SELECT 1 FROM information_schema.KEY_COLUMN_USAGE
        WHERE REFERENCED_TABLE_SCHEMA IS NOT NULL
          AND BINARY $referenced = BINARY $name AND BINARY $owner <> BINARY $name)")" ||
        fail "Could not check foreign keys. The destination has not been changed."
    [[ "$found" == 0 ]] ||
        fail "Another database has a foreign key referencing $1. Choose a new destination or review the dependency before replacing it. No changes were made."
}

confirm_destination() {
    local schema="$1" expected="$2" identity actual
    identity="$(query 'SELECT @@server_uuid')" || fail "Could not recheck the MySQL server. No destination change was made."
    [[ "$identity" == "$server_uuid" ]] || fail "The MySQL server changed. Reconnect before retrying."
    actual="$(schema_info "$schema")" || fail "Could not recheck the destination database. No destination change was made."
    [[ "$actual" == "$expected" ]] || fail "The destination changed while the operation was being prepared."
    if [[ -n "$actual" ]]; then check_external_references "$schema"; fi
}

verify_snapshot_payload() {
    local folder="$1" state="$2" digest="$3"
    case "$state" in
        present)
            [[ -f "$folder/database.sql" && ! -L "$folder/database.sql" && "$digest" =~ ^[a-f0-9]{64}$ ]] || fail "The saved SQL backup is missing."
            [[ "$(checksum "$folder/database.sql")" == "$digest" ]] || fail "The saved SQL backup failed its integrity check."
            ;;
        absent)
            [[ "$digest" == - && ! -e "$folder/database.sql" && ! -L "$folder/database.sql" ]] ||
                fail "The saved absence record conflicts with its database backup."
            ;;
        *) fail "The saved restore point is invalid." ;;
    esac
}

check_cancellation() {
    if [[ -n "${MMS_TRANSFER_DECISION:-}" && -d "$MMS_TRANSFER_DECISION" ]]; then
        say "Canceled before writing. The destination has not been changed."
        exit 125
    fi
}

finish_transfer() {
    [[ -n "${MMS_TRANSFER_DECISION:-}" ]] || return 0
    # The app and this process compete for the same directory in a private folder.
    if ! /bin/mkdir "$MMS_TRANSFER_DECISION" 2>/dev/null; then
        if [[ -d "$MMS_TRANSFER_DECISION" ]]; then
            recover_operation "$target" "$snapshot_folder" canceled
        fi
        say "Could not confirm the transfer. Restoring the previous state."
        recover_operation "$target" "$snapshot_folder"
    fi
}

recover_operation() {
    local schema="$1" folder="$2" id saved_server saved_schema state cs co created kind digest extra
    # Recover against the record created by this operation, even if another
    # process changes the on-disk metadata during the import.
    IFS=$'\t' read -r id saved_server saved_schema state cs co created kind digest extra <<< "$snapshot_record" ||
        fail "The restore point could not be read."
    [[ "$id" == "${folder##*/}" && "$saved_server" == "$server_uuid" && "$saved_schema" == "$schema" && -z "$extra" ]] ||
        fail "The restore point does not match this destination."
    validate_defaults "$cs" "$co"
    verify_snapshot_payload "$work/recovery" "$state" "$digest"
    local identity
    identity="$(query 'SELECT @@server_uuid')" || fail "MySQL is unavailable. Your saved restore point is available."
    [[ "$identity" == "$server_uuid" ]] || fail "The MySQL server changed. Your saved restore point is available."
    say "The operation failed. Attempting to restore the saved destination."
    if import_snapshot "$schema" "$state" "$cs" "$co" "$work/recovery"; then
        # No objects from the failed import remain. Fall back to locking on cleanup if needed.
        if [[ -n "$active_user" ]] && query "DROP USER '$active_user'@'$account_host'"; then
            active_user=""
        fi
        if [[ "${3:-}" == canceled ]]; then
            say "Canceled. The previous destination was restored."
            exit 125
        fi
        fail "The operation stopped and the previous destination was restored."
    fi
    fail "Automatic recovery failed. Use Revert Restore with the saved point for $schema after MySQL is available."
}

check_cancellation
if [[ "$action" == revert ]]; then
    [[ $# -eq 2 && "$1" =~ ^[a-f0-9-]{36}$ ]] || fail "Select a saved restore point."
    folder="$store/$1"
    [[ -d "$folder" && -O "$folder" && ! -L "$folder" && -f "$folder/snapshot.tsv" && ! -L "$folder/snapshot.tsv" ]] || fail "The restore point is missing."
    IFS= read -r record < "$folder/snapshot.tsv" || fail "The restore point could not be read."
    [[ "$record" == "$2" ]] || fail "The restore point changed after selection. Refresh the list and review it again."
    IFS=$'\t' read -r id saved_server target state cs co created kind digest extra <<< "$record"
    [[ "$id" == "$1" && "$saved_server" == "$server_uuid" && -z "$extra" ]] || fail "This restore point belongs to a different MySQL instance."
    validate_name "$target"
    validate_defaults "$cs" "$co"
    # Verify and import the same private copy. The snapshot on disk may change
    # while the current destination is being backed up.
    if [[ "$state" == present ]]; then
        [[ -f "$folder/database.sql" && ! -L "$folder/database.sql" ]] || fail "The saved SQL backup is missing."
        /bin/cp -c "$folder/database.sql" "$work/database.sql" || fail "Could not stage the saved database. No changes were made."
        folder="$work"
    fi
    verify_snapshot_payload "$folder" "$state" "$digest"
    current="$(schema_info "$target")"
    if [[ "$state" == absent && -z "$current" ]]; then
        say "The destination is already absent."
        exit 0
    fi
    if [[ -n "$current" ]]; then check_external_references "$target"; fi
    snapshot "$target" revert "$current"
    confirm_destination "$target" "$current"
    check_cancellation
    say "Reverting $target."
    if ! import_snapshot "$target" "$state" "$cs" "$co" "$folder"; then
        recover_operation "$target" "$snapshot_folder"
    fi
    finish_transfer
    say "Reverted $target. Its previous state is available in Revert Restore."
    exit 0
fi

[[ $# -eq 8 || $# -eq 11 ]] || fail "Choose a source and destination first."
input_encoding="${9:-utf8mb4}"; input_packet="${10:-default}"; input_fk="${11:-preserve}"
case "$input_encoding" in utf8mb4|utf8|latin1) ;; *) fail "Choose a supported SQL input encoding." ;; esac
case "$input_packet" in default|64|128|256|512) ;; *) fail "Choose a supported client packet limit." ;; esac
case "$input_fk" in preserve|skip) ;; *) fail "Choose a valid foreign-key option." ;; esac
target="$1" cs="$2" co="$3" source_kind="$4" source="$5" operation="$6" expected="$7"
[[ "$8" == "$server_uuid" ]] || fail "The MySQL server changed since the selection was confirmed. Reconnect before restoring."
validate_name "$target"
case "$operation" in restore|sync) ;; *) fail "Unknown restore operation." ;; esac
case "$expected" in new|replace) ;; *) fail "Confirm whether the destination is new or being replaced." ;; esac
current="$(schema_info "$target")"
if [[ "$expected" == replace ]]; then
    [[ -n "$current" ]] || fail "The destination no longer exists. Reconnect and review it."
    IFS=$'\t' read -r actual cs co <<< "$current"
    [[ "$actual" == "$target" ]] || fail "Reconnect and select the database by its displayed name."
    check_external_references "$target"
elif [[ -n "$current" ]]; then
    fail "The new database name already exists. Reconnect and select it explicitly to replace it."
fi
validate_defaults "$cs" "$co"
dump="$work/input.sql"
hint="$target"
case "$source_kind" in
    file)
        [[ -f "$source" && -r "$source" && -s "$source" ]] || fail "Choose a readable, nonempty SQL dump."
        case "$source" in
            *.[sS][qQ][lL].[gG][zZ])
                # Keep a stable compressed copy and inflate it only as MySQL consumes it.
                dump="$work/input.sql.gz"
                /bin/cp -c "$source" "$dump" || fail "Could not copy the compressed SQL dump into temporary storage."
                ;;
            *.[sS][qQ][lL])
                # Keep the staging and final imports on the same input, cloning on APFS when possible.
                /bin/cp -c "$source" "$dump" || fail "Could not copy the SQL dump into temporary storage."
                ;;
            *) fail "Choose a .sql or .sql.gz dump." ;;
        esac
        ;;
    staged-sql)
        # The app owns this private, uncompressed dump until both import passes finish.
        [[ "$source" == /*.sql && -f "$source" && ! -L "$source" && -r "$source" ]] ||
            fail "The staged SQL dump is unavailable."
        dump="$source"
        ;;
    schema)
        validate_name "$source"
        source_info="$(schema_info "$source")"
        [[ -n "$source_info" && "$source_info" != "$current" ]] || fail "Choose a different source database on this connection."
        hint="$source"
        say "Exporting the source database $source."
        dump_database "$source" "$dump" || fail "The source database could not be exported."
        ;;
    *) fail "Choose a SQL file or a source database." ;;
esac
[[ -s "$dump" ]] || fail "The source dump is empty."

nonce="$(/usr/bin/openssl rand -hex 10)"
stage_name="mamp_restore_internal_$nonce"
say "Checking the import in a temporary schema on the selected server."
create_database "$stage_name" "$cs" "$co"
scratch="$stage_name"
use_scoped_account "$scratch" "mms_stage_$nonce" "$work/stage.cnf"
import_scoped "$scratch" "$hint" "$dump" "$scratch_user" "$work/stage.cnf" ||
    fail "MySQL could not import this dump. The destination has not been changed."
[[ -n "$(schema_info "$scratch")" ]] || fail "The dump removed its staging schema. The destination has not been changed."
# Compare object names and types across both passes. SQL can behave differently
# in the staging schema and the selected database even when both clients exit 0.
object_inventory() {
    # Use the spelling returned by SCHEMATA. A collation comparison can also
    # include objects from another database whose name differs by an accent.
    local schema="UNHEX('$(hex "$1")')"
    query "SELECT TABLE_TYPE, HEX(TABLE_NAME) FROM information_schema.TABLES WHERE BINARY TABLE_SCHEMA=$schema
        UNION ALL SELECT ROUTINE_TYPE, HEX(ROUTINE_NAME) FROM information_schema.ROUTINES WHERE BINARY ROUTINE_SCHEMA=$schema
        UNION ALL SELECT 'TRIGGER', HEX(TRIGGER_NAME) FROM information_schema.TRIGGERS WHERE BINARY TRIGGER_SCHEMA=$schema
        UNION ALL SELECT 'EVENT', HEX(EVENT_NAME) FROM information_schema.EVENTS WHERE BINARY EVENT_SCHEMA=$schema
        ORDER BY 1, 2"
}
object_inventory "$scratch" > "$work/staged-objects" ||
    fail "Could not verify the staged objects. The destination has not been changed."
if [[ "$expected" == replace && ! -s "$work/staged-objects" ]]; then
    fail "The import created no tables, views, routines or events. The destination has not been changed."
fi
query "DROP DATABASE $(identifier "$scratch")"
scratch=""
query "DROP USER '$scratch_user'@'$account_host'"
scratch_user=""

check_cancellation
confirm_destination "$target" "$current"
snapshot "$target" "$operation" "$current"
check_cancellation
use_scoped_account "$target" "mms_load_$nonce" "$work/load.cnf"
confirm_destination "$target" "$current"
check_cancellation
say "Writing $target."
if [[ -n "$current" ]] && ! query "DROP DATABASE $(identifier "$target")"; then
    fail "The destination could not be removed. Its backup is available in Revert Restore."
fi
if ! create_database "$target" "$cs" "$co"; then
    if [[ -n "$current" ]] && after_failure="$(schema_info "$target")" && [[ -z "$after_failure" ]]; then
        recover_operation "$target" "$snapshot_folder"
    fi
    fail "MySQL could not create the destination. Your saved restore point is available."
fi
load_started=yes
if ! import_scoped "$target" "$hint" "$dump" "$active_user" "$work/load.cnf"; then
    recover_operation "$target" "$snapshot_folder"
fi
confirmed="$(schema_info "$target")" || recover_operation "$target" "$snapshot_folder"
[[ -n "$confirmed" ]] || recover_operation "$target" "$snapshot_folder"
object_inventory "${confirmed%%$'\t'*}" > "$work/loaded-objects" ||
    recover_operation "$target" "$snapshot_folder"
if ! /usr/bin/cmp -s "$work/staged-objects" "$work/loaded-objects"; then
    say "The restored objects differ from the staging check."
    recover_operation "$target" "$snapshot_folder"
fi

definer="'$active_user@$account_host'"
objects="$(query "SELECT (SELECT COUNT(*) FROM information_schema.VIEWS WHERE DEFINER=$definer)
    + (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE DEFINER=$definer)
    + (SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE DEFINER=$definer)
    + (SELECT COUNT(*) FROM information_schema.EVENTS WHERE DEFINER=$definer)")" ||
    recover_operation "$target" "$snapshot_folder"
finish_transfer
if [[ "$objects" == 0 ]]; then
    query "DROP USER '$active_user'@'$account_host'" || recover_operation "$target" "$snapshot_folder"
else
    query "ALTER USER '$active_user'@'$account_host' ACCOUNT LOCK" || recover_operation "$target" "$snapshot_folder"
fi
active_user=""
say "Finished $target. A revert point is available in the Database menu."
