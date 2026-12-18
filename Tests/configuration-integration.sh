#!/bin/bash
# Transform copies and apply PRO uploads only in a disposable home directory.
set -euo pipefail
cd "$(dirname "$0")/.."
resources=Sources/MAMPMediaSetup/Resources
work="$(mktemp -d /tmp/mms-config.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
mamp=/Applications/MAMP
pro="/Applications/MAMP PRO.app/Contents/Resources"
source "$resources/mamp-installation.sh"
fixture="$work/Example.app"
mkdir -p "$fixture/Contents/MacOS"
cp "$pro/../Info.plist" "$fixture/Contents/Info.plist"
if read_mamp_bundle "$fixture" de.appsolute.mamppro; then exit 1; fi
binary="$fixture/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$fixture/Contents/Info.plist")"
touch "$binary"
chmod 700 "$binary"
if read_mamp_bundle "$fixture" de.appsolute.MAMP; then exit 1; fi
[[ "$(read_mamp_bundle "$fixture" de.appsolute.mamppro)" == "$(mamp_bundle_version pro)" ]]
mkdir -p "$work/php/bin"
touch "$work/php/bin/php"
chmod 700 "$work/php/bin/php"
if mamp_php_available "$work/php"; then exit 1; fi
touch "$work/php/bin/php-config"
chmod 700 "$work/php/bin/php-config"
mamp_php_available "$work/php"
transform() {
    local kind="$1" input="$2"
    shift 2
    perl "$resources/config.pl" "$kind" "$input" "$work/first" "$@"
    perl "$resources/config.pl" "$kind" "$work/first" "$work/second" "$@"
    cmp "$work/first" "$work/second"
}
bash "$resources/setup.sh" list > "$work/versions"
grep -q '^php' "$work/versions"
while IFS=$'\t' read -r type version; do
    [[ "$type" == php ]] || continue
    dir="$mamp/bin/php/php$version"
    bash "$resources/setup.sh" inspect both "$version" > "$work/inspect"
    transform php "$dir/conf/php.ini" yes keep keep ""
    "$dir/bin/php" -c "$work/first" -r '
        exit(ini_get("upload_max_filesize") === "2G" && ini_get("post_max_size") === "2112M" ? 0 : 1);'
    transform php "$dir/conf/php.ini.temp" yes shared shared ""
    grep -qx 'extension=imagick.so' "$work/first"
    grep -qx 'extension=gmp.so' "$work/first"
    echo "Verified PHP $version"
done < "$work/versions"
version="$(awk -F '\t' '$1=="php" {print $2; exit}' "$work/versions")"
# Redirect the copied setup script to a private standard installation. Use
# the actual MAMP PHP binary, including for post-install verification.
standard="$work/standard"
runtime="$standard/bin/php/php$version"
mkdir -p "$runtime/bin" "$runtime/conf" "$runtime/lib/php/extensions/test" "$standard/conf/apache" "$work/scan"
cp "$resources/config.pl" "$resources/mamp-installation.sh" "$work/"
sed "s|^mamp=/Applications/MAMP$|mamp=$standard|" "$resources/setup.sh" > "$work/setup.sh"
grep -Fxq "mamp=$standard" "$work/setup.sh"
export FIXTURE_PHP="$mamp/bin/php/php$version/bin/php"
ln -s "$mamp/bin/php/php$version/bin/php-cgi" "$runtime/bin/php-cgi"
export FIXTURE_APACHE="$standard/conf/apache/httpd.conf"
cat > "$runtime/bin/php" <<'SH'
#!/bin/bash
if [[ "$1" == -c ]]; then
    case "$FIXTURE_EDIT" in
        backup)
            for backup in "$2".pre-mamp-media.*; do
                printf 'external backup edit\n' > "$backup"
            done
            ;;
        apache) printf 'LimitRequestBody 2048\n' > "$FIXTURE_APACHE" ;;
        pro) touch "$FIXTURE_PENDING" ;;
    esac
fi
exec "$FIXTURE_PHP" "$@"
SH
chmod 700 "$runtime/bin/php"
printf '#!/bin/bash\necho "%s"\n' "$runtime/lib/php/extensions/test" > "$runtime/bin/php-config"
chmod 700 "$runtime/bin/php-config"
printf 'LimitRequestBody 0\n' > "$standard/conf/apache/httpd.conf"
ini="$runtime/conf/php.ini"
printf 'file_uploads = Off\nupload_max_filesize = "8G"\npost_max_size = 0 ; unlimited\n[HOST=site.test]\nupload_max_filesize = 3M\n' > "$ini"
apply_standard() { PHP_INI_SCAN_DIR="$work/scan" bash "$work/setup.sh" apply mamp "$version" uploads; }
cp "$ini" "$work/original.ini"
printf 'file_uploads = Off\n' > "$work/scan/override.ini"
if FIXTURE_EDIT=backup apply_standard > "$work/failed" 2>&1; then exit 1; fi
grep -q 'Configuration changes were rolled back' "$work/failed"
grep -q 'external backup edit' "$ini".pre-mamp-media.*
cmp "$ini" "$work/original.ini"
for limit in 'memory_limit = 128M' 'max_input_time = 12' 'max_execution_time = 20'; do
    printf '%s\n' "$limit" > "$work/scan/override.ini"
    if apply_standard > "$work/failed" 2>&1; then exit 1; fi
    grep -q 'Configuration changes were rolled back' "$work/failed"
    cmp "$ini" "$work/original.ini"
done
rm "$work/scan/override.ini"
if FIXTURE_EDIT=apache apply_standard > "$work/changed" 2>&1; then exit 1; fi
grep -q 'changed during setup' "$work/changed"
cmp "$ini" "$work/original.ini"
grep -Fxq 'LimitRequestBody 2048' "$FIXTURE_APACHE"
printf 'LimitRequestBody 0\n' > "$FIXTURE_APACHE"
apply_standard > "$work/standard-result"
grep -Fxq 'file_uploads = On' "$ini"
grep -Fxq 'upload_max_filesize = "8G"' "$ini"
grep -Fxq 'post_max_size = 0 ; unlimited' "$ini"
grep -Fxq 'upload_max_filesize = 3M' "$ini"
apply_standard > "$work/standard-repeat"
grep -q 'already in place' "$work/standard-repeat"
bash "$work/setup.sh" inspect mamp "$version" > "$work/standard-inspect"
grep -q 'Per-site overrides' "$work/standard-inspect"
if grep -q 'upload_max_filesize = 3M' "$work/standard-inspect"; then exit 1; fi
echo 'Verified standard MAMP upload setup, rollback and scoped inspection in a temporary installation'
home="$work/home"
data="$home/Library/Application Support/appsolute/MAMP PRO"
mkdir -p "$data/templates-unsaved"
touch "$data/templates-unsaved/php$version.ini.temp"
if HOME="$home" bash "$resources/setup.sh" inspect pro "$version" > "$work/pending-inspect" 2>&1; then exit 1; fi
grep -q 'Save the open MAMP PRO template' "$work/pending-inspect"
rm "$data/templates-unsaved/php$version.ini.temp"
touch "$data/templates-unsaved/httpd.conf.temp"
apply_pro() { HOME="$home" bash "$resources/setup.sh" apply pro "$version" uploads; }
if apply_pro > "$work/blocked" 2>&1; then exit 1; fi
grep -q 'Save the open MAMP PRO template' "$work/blocked"
[[ ! -e "$data/templates" ]]
rm "$data/templates-unsaved/httpd.conf.temp"
ln -s "$work/nonexistent" "$data/templates-unsaved/nginx.conf.temp"
if apply_pro > "$work/blocked" 2>&1; then exit 1; fi
grep -q 'Save the open MAMP PRO template' "$work/blocked"
[[ ! -e "$data/templates" ]]
rm "$data/templates-unsaved/nginx.conf.temp"
apply_pro > "$work/applied"
grep -q '^upload_max_filesize = 2G' "$data/templates/php$version.ini.temp"
grep -q '^LimitRequestBody 2214592512' "$data/templates/httpd.conf.temp"
grep -q 'client_max_body_size 2112m;' "$data/templates/nginx.conf.temp"
apply_pro > "$work/repeated"
grep -q 'already in place' "$work/repeated"
cp "$work/original.ini" "$ini"
export FIXTURE_PENDING="$data/templates-unsaved/php$version.ini.temp"
if HOME="$home" FIXTURE_EDIT=pro PHP_INI_SCAN_DIR="$work/scan" bash "$work/setup.sh" apply both "$version" uploads > "$work/pending-final" 2>&1; then exit 1; fi
grep -q 'Save the open MAMP PRO template' "$work/pending-final"
cmp "$ini" "$work/original.ini"
[[ -f "$FIXTURE_PENDING" ]]
rm "$FIXTURE_PENDING"
echo 'Verified MAMP PRO upload setup in a temporary home'
cat > "$work/paths.conf" <<'CONFIG'
FastCgiServer /Applications/MAMP/fcgi-bin/php.fcgi -initial-env PATH="/usr/bin:/Applications/Test Tools/bin" -flush
FastCgiServer "/Applications/MAMP/fcgi-bin/php.fcgi" -initial-env 'PATH=/bin:/Test Tools' -idle-timeout 180
<Directory "/Applications/MAMP/fcgi-bin/">
    SetEnv PATH "/usr/bin:/Applications/Test Tools/bin"
</Directory>
CONFIG
transform apache "$work/paths.conf" no /opt/homebrew/bin
grep -Fq -- '-initial-env PATH="/usr/bin:/Applications/Test Tools/bin:/opt/homebrew/bin" -flush' "$work/first"
grep -Fq -- "-initial-env 'PATH=/bin:/Test Tools:/opt/homebrew/bin' -idle-timeout 180" "$work/first"
grep -Fxq '    SetEnv PATH "/usr/bin:/Applications/Test Tools/bin:/opt/homebrew/bin"' "$work/first"
printf 'open_basedir = "" ; unrestricted\nauto_prepend_file = ""\n' > "$work/empty.ini"
transform php "$work/empty.ini" no keep keep /hook.php
grep -Fxq 'auto_prepend_file = "/hook.php"' "$work/first"
printf '[HOST=private.test]\nopen_basedir = "/local only"\n' > "$work/restricted.ini"
transform php "$work/restricted.ini" no keep keep /hook.php
cmp "$work/restricted.ini" "$work/first"
transform apache "$mamp/conf/apache/httpd.conf" yes /opt/homebrew/bin
"$mamp/Library/bin/httpd" -t -f "$work/first"
transform apache "$pro/httpd.conf" yes ""
grep -q '^LimitRequestBody 2214592512' "$work/first"
for config in "$pro/nginx.conf" "$mamp/conf/nginx/nginx.conf"; do
    transform nginx "$config" yes
    grep -q 'client_max_body_size 2112m;' "$work/first"
done
printf '[PHP]\r\nauto_prepend_file = "/custom.php"\r\n[HOST=example.test]\r\nupload_max_filesize = 8M\r\n' > "$work/site.ini"
transform php "$work/site.ini" yes keep keep /other.php
grep -q '/custom.php' "$work/first"
grep -q 'upload_max_filesize = 8M' "$work/first"
printf 'memory_limit = "4G"\nmax_input_time = 600\nmax_execution_time = 0\nmax_input_vars = 8000\n' > "$work/higher.ini"
transform php "$work/higher.ini" yes keep keep ""
grep -qx 'memory_limit = "4G"' "$work/first"
grep -qx 'max_input_time = 600' "$work/first"
grep -qx 'max_execution_time = 0' "$work/first"
grep -qx 'max_input_vars = 8000' "$work/first"
printf 'memory_limit = -1\nmax_input_time = 30\nmax_execution_time = 60\n' > "$work/unlimited.ini"
transform php "$work/unlimited.ini" yes keep keep ""
grep -qx 'memory_limit = -1' "$work/first"
grep -qx 'max_input_time = 300' "$work/first"
grep -qx 'max_execution_time = 120' "$work/first"
printf 'events {}\nhttp # settings\n# comment\n{\n  server {\n    client_max_body_size 1m;\n  }\n}\n' > "$work/split.conf"
transform nginx "$work/split.conf" yes
grep -qx '    client_max_body_size 2112m;' "$work/first"
grep -qx '    client_max_body_size 1m;' "$work/first"
printf '  ServerRoot "/tmp"\n<VirtualHost *:80>\n    LimitRequestBody 12345\n</VirtualHost>\n' > "$work/apache.conf"
transform apache "$work/apache.conf" yes ""
grep -qx 'LimitRequestBody 2214592512' "$work/first"
grep -qx '    LimitRequestBody 12345' "$work/first"
printf 'http { # }\n  client_max_body_size 2m;\n  server {\n    client_max_body_size 1m;\n    location / {\n      client_max_body_size 32k;\n    }\n  }\n}\n' > "$work/nginx.conf"
transform nginx "$work/nginx.conf" yes
grep -qx '  client_max_body_size 2112m;' "$work/first"
grep -qx '    client_max_body_size 1m;' "$work/first"
grep -qx '      client_max_body_size 32k;' "$work/first"
echo 'Configuration integration passed'
