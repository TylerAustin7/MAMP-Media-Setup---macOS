#!/bin/bash
# Transform copies and apply PRO uploads only in a disposable home directory.
set -euo pipefail
cd "$(dirname "$0")/.."
resources=Sources/MAMPMediaSetup/Resources
work="$(mktemp -d /tmp/mms-config.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
mamp=/Applications/MAMP
pro="/Applications/MAMP PRO.app/Contents/Resources"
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
home="$work/home"
data="$home/Library/Application Support/appsolute/MAMP PRO"
mkdir -p "$data/templates-unsaved"
touch "$data/templates-unsaved/httpd.conf.temp"
apply_pro() { HOME="$home" bash "$resources/setup.sh" apply pro "$version" uploads; }
if apply_pro > "$work/blocked" 2>&1; then exit 1; fi
grep -q 'Save the open MAMP PRO template' "$work/blocked"
[[ ! -e "$data/templates" ]]
rm "$data/templates-unsaved/httpd.conf.temp"
apply_pro > "$work/applied"
grep -q '^upload_max_filesize = 2G' "$data/templates/php$version.ini.temp"
grep -q '^LimitRequestBody 2214592512' "$data/templates/httpd.conf.temp"
grep -q 'client_max_body_size 2112m;' "$data/templates/nginx.conf.temp"
apply_pro > "$work/repeated"
grep -q 'already in place' "$work/repeated"
echo 'Verified MAMP PRO upload setup in a temporary home'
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
