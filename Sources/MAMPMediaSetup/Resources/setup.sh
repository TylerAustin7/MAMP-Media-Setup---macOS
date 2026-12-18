#!/bin/bash
set -Eeuo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C

mamp=/Applications/MAMP
pro="/Applications/MAMP PRO.app"
pro_data="$HOME/Library/Application Support/appsolute/MAMP PRO"
resources="$(cd "$(dirname "$0")" && pwd)"
source "$resources/mamp-installation.sh"
action="${1:-}"
edition="${2:-}"
version="${3:-}"
flags="${4:-}"
uid="$(/usr/bin/id -u)"

say() { printf '%s\n' "$*"; }
fail() { say "$*" >&2; exit 1; }

if [[ "$action" == list ]]; then
    active="$(/usr/bin/defaults read de.appsolute.MAMP phpVersion 2>/dev/null || true)"
    printf 'active\t%s\n' "$active"
    pro_active="$(/usr/bin/defaults read de.appsolute.mamppro phpVersion 2>/dev/null || true)"
    printf 'pro-active\t%s\n' "$pro_active"
    for installed_edition in mamp pro; do
        if installed_version="$(mamp_bundle_version "$installed_edition")"; then
            printf 'installation\t%s\t%s\n' "$installed_edition" "$installed_version"
            if mamp_version_supported "$installed_version"; then
                printf 'edition\t%s\n' "$installed_edition"
            fi
        fi
    done
    for directory in "$mamp"/bin/php/php[0-9]*; do
        name="${directory##*/php}"
        if [[ "$name" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && mamp_php_available "$directory"; then
            printf 'php\t%s\n' "$name"
        fi
    done
    exit 0
fi

[[ "$uid" != 0 ]] || fail "Run MAMP Media Setup from your normal macOS account."
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Select an installed MAMP PHP version."
case "$edition" in
    mamp|pro|both) require_mamp_edition "$edition" || exit 1 ;;
    *) fail "Select MAMP, MAMP PRO, or Both." ;;
esac
php_root="$mamp/bin/php/php$version"
php="$php_root/bin/php"
mamp_php_available "$php_root" || fail "PHP $version is missing or incomplete in MAMP."
php_version="$("$php" -n -r 'echo PHP_VERSION;')"
[[ "$php_version" == "$version" ]] || fail "The installed PHP reports $php_version, but its folder is labeled $version."
ext="$("$php_root/bin/php-config" --extension-dir)"
[[ "$ext" == "$php_root"/lib/php/extensions/* && -d "$ext" && ! -L "$ext" ]] || fail "Unexpected MAMP extension directory: $ext"
standard_ini="$php_root/conf/php.ini"
pro_templates="$pro_data/templates"
pro_ini="$pro_templates/php$version.ini.temp"
pro_apache="$pro_templates/httpd.conf.temp"
pro_nginx="$pro_templates/nginx.conf.temp"
standard_apache="$mamp/conf/apache/httpd.conf"
standard_nginx="$mamp/conf/nginx/nginx.conf"

can_load() {
    "$php" -n -d "extension=$2" -r 'exit(extension_loaded($argv[1]) ? 0 : 1);' "$1" >/dev/null 2>&1
}

find_brew() {
    local candidate
    for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return
        fi
    done
    return 1
}

find_ffmpeg() {
    local candidate
    for candidate in /opt/homebrew/opt/ffmpeg/bin /usr/local/opt/ffmpeg/bin /opt/homebrew/bin /usr/local/bin; do
        if [[ -x "$candidate/ffmpeg" && -x "$candidate/ffprobe" ]] &&
           "$candidate/ffmpeg" -version >/dev/null 2>&1 && "$candidate/ffprobe" -version >/dev/null 2>&1; then
            printf '%s\n' "$candidate"
            return
        fi
    done
    return 1
}

check_pro_templates() {
    local name
    [[ ! -L "$pro_data" && ! -L "$pro_templates" && ! -L "$pro_data/templates-unsaved" ]] ||
        { say "MAMP PRO template folders must be real directories."; return 1; }
    for name in "php$version.ini.temp" httpd.conf.temp nginx.conf.temp; do
        [[ "${upload:-no}" == yes || "$name" == "php$version.ini.temp" ]] || continue
        [[ ! -L "$pro_templates/$name" && ( ! -e "$pro_templates/$name" || -f "$pro_templates/$name" ) ]] ||
            { say "Choose a regular MAMP PRO template for $name."; return 1; }
        [[ ! -e "$pro_data/templates-unsaved/$name" && ! -L "$pro_data/templates-unsaved/$name" ]] ||
            { say "Save the open MAMP PRO template $name, then try again."; return 1; }
    done
    return 0
}

inspect_ini() {
    local file="$1"
    if [[ -f "$file" && -r "$file" && ! -L "$file" ]]; then
        /usr/bin/perl -ne '
            if (/^[ \t]*\[(?:PATH|HOST)[ \t]*=/i) {
                print "Per-site overrides follow. Only global settings are shown.\n";
                last;
            }
            print if /^[ \t]*(?:file_uploads|upload_max_filesize|post_max_size|memory_limit|max_input_time|max_execution_time|auto_prepend_file)[ \t]*=/i
                || /^[ \t]*extension[ \t]*=[ \t]*["\x27]?(?:[^;\n"\x27]*\/)?(?:gmp|imagick)(?:\.so)?["\x27]?[ \t]*(?:;|$)/i;
        ' "$file"
    else
        fail "The PHP settings file is missing, linked, or unreadable: $file"
    fi
}

if [[ "$action" == inspect ]]; then
    say "PHP $version CLI"
    say "$php"
    if "$php" -n -r 'exit(extension_loaded("gmp") ? 0 : 1);'; then
        say "GMP · Built into PHP"
    elif can_load gmp "$ext/gmp.so"; then
        say "GMP · Module is installed"
    else
        say "GMP · A module build is needed"
    fi
    if "$php" -n -r 'exit(extension_loaded("imagick") ? 0 : 1);' || can_load imagick "$ext/imagick.so"; then
        say "Imagick · Available for this PHP"
    else
        say "Imagick · No compatible bundled module found"
    fi
    if media_bin="$(find_ffmpeg)"; then
        say "FFmpeg and FFprobe · $media_bin"
    else
        say "FFmpeg and FFprobe · Installation needed"
    fi
    if [[ "$edition" != pro ]]; then
        say ""; say "MAMP PHP configuration"
        inspect_ini "$standard_ini"
    fi
    if [[ "$edition" != mamp ]]; then
        say ""; say "MAMP PRO PHP template"
        check_pro_templates || exit 1
        if [[ -f "$pro_ini" ]]; then
            inspect_ini "$pro_ini"
        else
            say "Using MAMP PRO’s bundled PHP template. No custom template exists."
            inspect_ini "$php_root/conf/php.ini.temp"
        fi
    fi
    exit 0
fi

[[ "$action" == apply || "$action" == build-check ]] || fail "Unknown operation."

work="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/mamp-media-setup.XXXXXXXX")"
cleanup() { /bin/rm -rf "$work"; }
trap cleanup EXIT
trap 'say "Setup stopped. Check the last step shown above." >&2' ERR
upload=no
want_gmp=no
want_imagick=no
want_ffmpeg=no
[[ ",$flags," != *,uploads,* ]] || upload=yes
[[ ",$flags," != *,gmp,* ]] || want_gmp=yes
[[ ",$flags," != *,imagick,* ]] || want_imagick=yes
[[ ",$flags," != *,ffmpeg,* ]] || want_ffmpeg=yes
if [[ "$action" == apply && ! "$flags" =~ ^(gmp|imagick|ffmpeg|uploads)(,(gmp|imagick|ffmpeg|uploads))*$ ]]; then
    fail "Select at least one supported change."
fi

fetch() {
    /usr/bin/curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --location --silent --show-error \
        --retry 2 --connect-timeout 15 --max-time 180 --output "$2" "$1"
}

build_gmp() {
    local gmp_archive=gmp-6.3.0.tar.xz
    local php_archive="php-$version.tar.xz"
    local metadata="$work/php-release.json"
    local checksum museum distribution arch jobs build_path
    [[ -x "$php_root/bin/phpize" ]] || fail "PHP $version is missing phpize. Reinstall that PHP version in MAMP."
    /usr/bin/xcode-select -p >/dev/null 2>&1 || fail "Install Apple’s command-line developer tools with xcode-select --install, then try GMP again."
    build_path="$mamp/Library/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    PATH="$build_path" command -v autoconf >/dev/null || fail "A GMP module build requires GNU Autoconf. Install it with Homebrew and rerun setup."
    arch="$("$php" -n -r 'echo php_uname("m");')"
    case "$arch" in
        arm64) arch=aarch64 ;;
        x86_64) ;;
        *) fail "Unsupported PHP architecture: $arch" ;;
    esac
    jobs="$(/usr/sbin/sysctl -n hw.ncpu 2>/dev/null || printf 4)"
    [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || jobs=4
    if (( jobs > 8 )); then jobs=8; fi

    say "Downloading and checking the official PHP $version and GNU GMP 6.3.0 sources."
    fetch "https://www.php.net/releases/index.php?json&version=$version" "$metadata"
    read -r checksum museum < <(/usr/bin/perl -MJSON::PP -e '
        local $/; my $release = decode_json(<STDIN>);
        my ($version, $filename) = @ARGV[0, 1];
        die "PHP release version does not match the selected binary\n" if ($release->{version} // "") ne $version;
        for my $source (@{$release->{source} // []}) {
            if ($source->{filename} eq $filename && ($source->{sha256} // "") =~ /\A[a-f0-9]{64}\z/) {
                print "$source->{sha256} ", ($release->{museum} ? 1 : 0), "\n";
                exit 0;
            }
        }
        die "PHP.net did not publish a SHA-256 checksum for this release\n"
    ' "$version" "$php_archive" < "$metadata")
    [[ "$checksum" =~ ^[a-f0-9]{64}$ ]] || fail "PHP.net did not return an exact verified source release for PHP $version."
    distribution="https://www.php.net/distributions"
    if [[ "$museum" == 1 ]]; then distribution="https://museum.php.net/php${version%%.*}"; fi
    fetch "$distribution/$php_archive" "$work/$php_archive"
    fetch "https://ftp.gnu.org/gnu/gmp/$gmp_archive" "$work/$gmp_archive"

    (
        cd "$work"
        printf '%s  %s\n' "$checksum" "$php_archive" \
            a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898 "$gmp_archive" |
            /usr/bin/shasum -a 256 -c -
        /usr/bin/tar -xf "$gmp_archive"
        /usr/bin/tar -xf "$php_archive" "php-$version/ext/gmp"
    )

    say "Building GNU GMP for $arch."
    (
        export PATH="$build_path"
        cd "$work/gmp-6.3.0"
        lt_cv_sys_max_cmd_len=131072 ./configure --build="$arch-apple-darwin$(/usr/bin/uname -r)" \
            --prefix="$work/gmp-local" --disable-shared --enable-static --with-pic | /usr/bin/tail -12
        /usr/bin/make -j "$jobs" | /usr/bin/tail -8
        /usr/bin/make install | /usr/bin/tail -4
    )

    say "Building gmp.so with the installed PHP $version headers."
    (
        export PATH="$build_path"
        cd "$work/php-$version/ext/gmp"
        "$php_root/bin/phpize"
        lt_cv_sys_max_cmd_len=131072 ./configure --with-php-config="$php_root/bin/php-config" \
            --with-gmp="$work/gmp-local" | /usr/bin/tail -12
        /usr/bin/make -j "$jobs" | /usr/bin/tail -9
    )
    candidate="$work/php-$version/ext/gmp/modules/gmp.so"
    "$php" -n -d "extension=$candidate" -r '
        if (!extension_loaded("gmp") || gmp_strval(gmp_pow(2, 128)) !== "340282366920938463463374607431768211456") {
            fwrite(STDERR, "GMP did not pass the PHP runtime verification.\n"); exit(1);
        }
        printf("GMP %s passed a 128-bit arithmetic check on PHP %s.\n", GMP_VERSION, PHP_VERSION);
    '
}

if [[ "$action" == build-check ]]; then
    build_gmp
    exit 0
fi

require_config() {
    [[ -f "$1" && -r "$1" && ! -L "$1" ]] ||
        fail "The configuration file is missing, linked, or unreadable: $1"
}

# Check configuration inputs before building modules or installing Homebrew tools.
if [[ "$edition" != pro ]]; then
    require_config "$standard_ini"
    if [[ "$upload" == yes ]]; then
        [[ -f "$php_root/bin/php-cgi" && -x "$php_root/bin/php-cgi" ]] ||
            fail "PHP $version is missing php-cgi. Reinstall this PHP version in MAMP to verify upload settings."
    fi
    if [[ "$upload" == yes || "$want_ffmpeg" == yes ]]; then require_config "$standard_apache"; fi
    if [[ "$upload" == yes && ( -e "$standard_nginx" || -L "$standard_nginx" || -x "$mamp/Library/sbin/nginx" ) ]]; then
        require_config "$standard_nginx"
    fi
fi
if [[ "$edition" != mamp ]]; then
    check_pro_templates || exit 1
    php_template="$pro_ini"
    [[ -f "$php_template" ]] || php_template="$php_root/conf/php.ini.temp"
    require_config "$php_template"
    if [[ "$upload" == yes ]]; then
        apache_template="$pro_apache"
        [[ -f "$apache_template" ]] || apache_template="$pro/Contents/Resources/httpd.conf"
        nginx_template="$pro_nginx"
        [[ -f "$nginx_template" ]] || nginx_template="$pro/Contents/Resources/nginx.conf"
        require_config "$apache_template"
        require_config "$nginx_template"
    fi
fi

staged=()
targets=()
existing=()
backups=()
watched=()
watch_file() {
    local index="${#watched[@]}"
    /bin/cp -p "$2" "$work/watch.$index"
    watched+=("$1")
}

check_watched() {
    local i file
    if [[ "$edition" != mamp ]]; then check_pro_templates || return 1; fi
    for (( i=0; i<${#watched[@]}; i++ )); do
        file="${watched[i]}"
        [[ -f "$file" && ! -L "$file" ]] && /usr/bin/cmp -s "$file" "$work/watch.$i" ||
            { say "$file changed during setup. Review the settings and try again."; return 1; }
    done
    return 0
}

stage_file() {
    local kind="$1" source="$2" target="$3"
    shift 3
    local index="${#targets[@]}" next baseline
    next="$work/staged.$index"
    baseline="$work/config-input.$index"
    [[ -f "$source" && ! -L "$source" && ! -L "$target" && ( ! -e "$target" || -f "$target" ) ]] ||
        fail "Cannot safely read or replace $target."
    if [[ "$source" == "$target" ]]; then
        /bin/cp -p "$source" "$baseline"
        /usr/bin/perl "$resources/config.pl" "$kind" "$baseline" "$next" "$@"
        [[ ! -L "$target" ]] && /usr/bin/cmp -s "$target" "$baseline" ||
            fail "$target changed during setup. Run setup again."
        if /usr/bin/cmp -s "$baseline" "$next"; then
            watch_file "$target" "$baseline"
            /bin/rm -f "$baseline"
            return 0
        fi
    else
        [[ ! -e "$target" ]] || fail "$target was created while setup was preparing it."
        # Generate a new PRO template from the same snapshot we recheck.
        local snapshot="$work/watch.${#watched[@]}"
        watch_file "$source" "$source"
        /usr/bin/perl "$resources/config.pl" "$kind" "$snapshot" "$next" "$@"
        [[ ! -e "$target" && ! -L "$target" ]] || fail "$target was created while setup was preparing it."
    fi
    queue_file "$next" "$target" "$baseline"
}

queue_file() {
    local contents="$1" target="$2" baseline="${3:-$2}" index="${#targets[@]}"
    [[ ! -L "$target" && ( ! -e "$target" || -f "$target" ) ]] || fail "Cannot safely replace $target."
    staged+=("$contents")
    targets+=("$target")
    if [[ -f "$baseline" ]]; then
        /bin/cp -p "$baseline" "$work/original.$index"
        existing+=(yes)
    else
        existing+=(no)
    fi
}

gmp_mode=keep
imagick_mode=keep
candidate=""
if [[ "$want_imagick" == yes ]]; then
    if "$php" -n -r 'exit(extension_loaded("imagick") ? 0 : 1);'; then
        imagick_mode=builtin
    elif can_load imagick "$ext/imagick.so"; then
        "$php" -n -d "extension=$ext/imagick.so" -r '
            $image = new Imagick();
            $image->newImage(12, 12, "white", "png");
            if (substr($image->getImageBlob(), 0, 8) !== "\x89PNG\r\n\x1a\n") { exit(1); }
            printf("Imagick %s produced a PNG on PHP %s.\n", phpversion("imagick"), PHP_VERSION);
        '
        imagick_mode=shared
    else
        fail "PHP $version has no working bundled Imagick module. Reinstall this PHP build in MAMP or rerun setup with Imagick deselected."
    fi
fi

if [[ "$upload" == yes ]]; then
    "$php" -n -r 'if (PHP_INT_SIZE !== 8) { fwrite(STDERR, "2 GiB uploads require 64-bit PHP.\n"); exit(1); }'
fi

if [[ "$want_gmp" == yes ]]; then
    if "$php" -n -r 'exit(extension_loaded("gmp") ? 0 : 1);'; then
        gmp_mode=builtin
    else
        gmp_mode=shared
        if can_load gmp "$ext/gmp.so"; then
            say "Reusing the verified GMP module for PHP $version."
        else
            build_gmp
            queue_file "$candidate" "$ext/gmp.so"
        fi
    fi
fi

media_bin=""
hook=""
if [[ "$want_ffmpeg" == yes ]]; then
    if ! media_bin="$(find_ffmpeg)"; then
        brew="$(find_brew)" || fail "Install Homebrew from https://brew.sh, then run setup again to install FFmpeg and FFprobe."
        say "Installing FFmpeg and FFprobe with Homebrew."
        /usr/bin/env HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_INSTALL_CLEANUP=1 \
            HOMEBREW_NO_INSTALL_UPGRADE=1 "$brew" install ffmpeg
        media_bin="$(find_ffmpeg)" || fail "Homebrew completed but FFmpeg or FFprobe could not run."
    fi
    say "FFmpeg: $media_bin/ffmpeg"
    say "FFprobe: $media_bin/ffprobe"
    hook_dir="/Users/Shared/MAMP Media Setup-$uid"
    if [[ ! -e "$hook_dir" && ! -L "$hook_dir" ]]; then
        /bin/mkdir -m 0755 "$hook_dir"
    fi
    [[ -d "$hook_dir" && ! -L "$hook_dir" && -O "$hook_dir" && "$(stat -f %Lp "$hook_dir")" == 755 ]] ||
        fail "Unexpected permissions on the shared PHP support folder: $hook_dir"
    hook="$hook_dir/media-path.php"
    [[ ! -L "$hook" ]] || fail "The PHP support file must not be a symbolic link: $hook"
    cat > "$work/media-path.php" <<PHP
<?php
(static function (): void {
    if (!function_exists('putenv') || !function_exists('getenv')) {
        return;
    }
    \$directory = '$media_bin';
    \$path = getenv('PATH', true) ?: '/usr/bin:/bin:/usr/sbin:/sbin';
    if (!in_array(\$directory, explode(PATH_SEPARATOR, \$path), true)) {
        putenv('PATH=' . \$path . PATH_SEPARATOR . \$directory);
    }
})();
PHP
    "$php" -n -l "$work/media-path.php"
    if [[ ! -f "$hook" ]] || ! /usr/bin/cmp -s "$work/media-path.php" "$hook"; then
        queue_file "$work/media-path.php" "$hook"
    else
        watch_file "$hook" "$work/media-path.php"
    fi
fi

if [[ "$edition" != pro ]]; then
    say "Preparing standard MAMP PHP, Apache, and nginx settings."
    stage_file php "$standard_ini" "$standard_ini" "$upload" "$gmp_mode" "$imagick_mode" "$hook"
    if [[ "$upload" == yes || -n "$media_bin" ]]; then
        stage_file apache "$standard_apache" "$standard_apache" "$upload" "$media_bin"
    fi
    if [[ "$upload" == yes && -f "$standard_nginx" ]]; then
        stage_file nginx "$standard_nginx" "$standard_nginx" "$upload"
    fi
fi
if [[ "$edition" != mamp ]]; then
    say "Preparing persistent MAMP PRO templates."
    check_pro_templates || exit 1
    /bin/mkdir -p "$pro_templates"
    check_pro_templates || exit 1
    if [[ "$upload" == yes || "$want_gmp" == yes || "$want_imagick" == yes || -n "$hook" ]]; then
        stage_file php "$php_template" "$pro_ini" "$upload" "$gmp_mode" "$imagick_mode" "$hook"
    fi
    if [[ "$upload" == yes ]]; then
        stage_file apache "$apache_template" "$pro_apache" "$upload" ""
        stage_file nginx "$nginx_template" "$pro_nginx" "$upload"
    fi
fi

validate_nginx() {
    local source="$1" target="$2" temporary result=0
    temporary="$(/usr/bin/mktemp "${target%/*}/.mamp-media-nginx.XXXXXXXX")" || return 1
    if ! /bin/cp "$source" "$temporary"; then
        result=1
    elif /usr/bin/perl -e 'alarm 30; exec @ARGV or die "Could not run nginx: $!\n";' \
            "$mamp/Library/sbin/nginx" -t -e stderr -c "$temporary"; then
        result=0
    else
        result=$?
        if [[ "$result" == 142 ]]; then say "Nginx did not finish validating its configuration within 30 seconds."; fi
    fi
    /bin/rm -f "$temporary"
    return "$result"
}

changed=0
publish_file() {
    /usr/bin/perl -e 'rename($ARGV[0], $ARGV[1]) or die "Could not replace $ARGV[1]: $!\n";' "$1" "$2"
}

restore_saved_file() {
    local target="$1" backup="$2" installed="$3" temporary
    temporary="$(/usr/bin/mktemp "$target.rollback-media.XXXXXXXX")" || return 1
    if ! /bin/cp -p "$backup" "$temporary" ||
       [[ -L "$target" ]] || ! /usr/bin/cmp -s "$target" "$installed" ||
       ! publish_file "$temporary" "$target"; then
        /bin/rm -f "$temporary"
        return 1
    fi
}

rollback() {
    local i failed=0
    for (( i=changed-1; i>=0; i-- )); do
        if [[ -L "${targets[i]}" ]] || ! /usr/bin/cmp -s "${targets[i]}" "${staged[i]}"; then
            say "Kept ${targets[i]} because it changed after setup installed it."
            if [[ "${existing[i]}" == yes ]]; then say "Original backup: ${backups[i]}"; fi
            failed=1
        elif [[ "${existing[i]}" == yes ]]; then
            restore_saved_file "${targets[i]}" "$work/original.$i" "${staged[i]}" ||
                { say "Restore from ${backups[i]}"; failed=1; }
        else
            /bin/rm -f "${targets[i]}" || { say "Remove the new file ${targets[i]} before retrying."; failed=1; }
        fi
    done
    return "$failed"
}

for (( i=0; i<${#targets[@]}; i++ )); do
    target="${targets[i]}"
    [[ -w "${target%/*}" ]] || fail "This account cannot write ${target%/*}."
    if [[ "$target" == "$standard_apache" ]]; then
        /usr/bin/perl -e 'alarm 30; exec @ARGV or die "Could not run Apache: $!\n";' \
            "$mamp/Library/bin/httpd" -t -f "${staged[i]}" ||
            fail "Apache validation failed or exceeded 30 seconds. No settings were installed."
    elif [[ "$target" == "$standard_nginx" && -x "$mamp/Library/sbin/nginx" ]]; then
        validate_nginx "${staged[i]}" "$target"
    fi
    if [[ "${existing[i]}" == yes ]]; then
        [[ ! -L "$target" ]] && /usr/bin/cmp -s "$target" "$work/original.$i" ||
            fail "$target changed during setup. Run setup again."
        backup="$(/usr/bin/mktemp "$target.pre-mamp-media.XXXXXXXX")"
        /bin/cp -p "$work/original.$i" "$backup"
        backups+=("$backup")
        say "Backup: $backup"
    else
        [[ ! -e "$target" && ! -L "$target" ]] || fail "$target was created while setup was preparing it."
        backups+=("")
    fi
done

commit() {
    local i target temporary
    check_watched || return 1
    for (( i=0; i<${#targets[@]}; i++ )); do
        target="${targets[i]}"
        if [[ "$target" == "$pro_templates/"* ]]; then check_pro_templates || return 1; fi
        temporary="$(/usr/bin/mktemp "$target.stage-media.XXXXXXXX")" || return 1
        if [[ "${existing[i]}" == yes ]]; then
            if [[ -L "$target" ]] || ! /usr/bin/cmp -s "$target" "$work/original.$i" || ! /bin/cp -p "$target" "$temporary"; then
                /bin/rm -f "$temporary"
                return 1
            fi
        elif [[ -e "$target" || -L "$target" ]] || ! /bin/chmod 0644 "$temporary"; then
            /bin/rm -f "$temporary"
            return 1
        fi
        if ! /bin/cat "${staged[i]}" > "$temporary"; then
            /bin/rm -f "$temporary"
            return 1
        fi
        if [[ "$target" == "$pro_templates/"* ]] && ! check_pro_templates; then
            /bin/rm -f "$temporary"
            return 1
        fi
        if [[ "${existing[i]}" == yes ]]; then
            if [[ -L "$target" ]] || ! /usr/bin/cmp -s "$target" "$work/original.$i" ||
               ! publish_file "$temporary" "$target"; then
                /bin/rm -f "$temporary"
                return 1
            fi
        else
            # Link only if the target is still absent. A concurrent file creation must win.
            if ! /usr/bin/perl -e 'link($ARGV[0], $ARGV[1]) or die "Could not create $ARGV[1]: $!\n";' "$temporary" "$target"; then
                /bin/rm -f "$temporary"
                return 1
            fi
            /bin/rm -f "$temporary"
        fi
        (( changed+=1 ))
        say "Updated $target"
    done
}
if ! commit; then
    rollback || fail "A configuration file could not be saved. Review the files listed above to finish recovery."
    fail "A configuration file could not be saved. Changes made during this attempt were rolled back."
fi

if [[ "$edition" != pro ]]; then
    if ! "$php" -c "$standard_ini" -r '
        [$upload, $gmp, $imagick, $ini] = array_slice($argv, 1);
        // MAMP also ships PHP versions predating ini_parse_quantity().
        $bytes = static function ($name) {
            $value = trim(ini_get($name));
            if (!preg_match("/^([0-9]+)([KMG]?)$/i", $value, $parts)) { return null; }
            $scale = ["" => 1, "K" => 1024, "M" => 1048576, "G" => 1073741824];
            return (int)$parts[1] * $scale[strtoupper($parts[2])];
        };
        $post = $bytes("post_max_size");
        if (!php_ini_loaded_file() || realpath(php_ini_loaded_file()) !== realpath($ini)
            || ($upload === "yes" && (!ini_get("file_uploads") || $bytes("upload_max_filesize") < 2147483648
                || (trim(ini_get("memory_limit")) !== "-1" && $bytes("memory_limit") < 2415919104)
                || ($post !== 0 && $post < 2214592512)))
            || ($gmp === "yes" && !extension_loaded("gmp"))
            || ($imagick === "yes" && !extension_loaded("imagick"))) {
            fwrite(STDERR, "The installed MAMP runtime could not verify the selected settings.\n");
            exit(1);
        }
    ' "$upload" "$want_gmp" "$want_imagick" "$standard_ini"; then
        rollback || fail "MAMP PHP verification failed. Review the files listed above to finish recovery."
        fail "MAMP PHP verification failed. Configuration changes were rolled back."
    fi
    if [[ "$upload" == yes ]]; then
        # CLI forces its own timeouts. Check the actual CGI values without
        # executing the site's prepend or append scripts.
        if ! result="$("$php_root/bin/php-cgi" -q -c "$standard_ini" -d auto_prepend_file= -d auto_append_file= <<'PHP'
<?php
foreach (["max_input_time" => 300, "max_execution_time" => 120] as $name => $minimum) {
    $value = trim(ini_get($name));
    if (!preg_match("/^[0-9]+$/", $value) || ((int)$value !== 0 && (int)$value < $minimum)) {
        exit(1);
    }
}
echo "timeouts verified";
PHP
        )" || [[ "$result" != *"timeouts verified" ]]; then
            rollback || fail "PHP-CGI verification failed. Review the files listed above to finish recovery."
            fail "PHP-CGI could not verify the upload time limits. Configuration changes were rolled back."
        fi
    fi
    say "Standard MAMP PHP settings passed the runtime check."
fi
verify_installation() {
    local i target
    check_watched || return 1
    for (( i=0; i<changed; i++ )); do
        target="${targets[i]}"
        [[ -f "$target" && ! -L "$target" ]] && /usr/bin/cmp -s "$target" "${staged[i]}" ||
            { say "$target changed during verification."; return 1; }
    done
    return 0
}
if ! verify_installation; then
    rollback || fail "Setup detected other edits. Review the files listed above to finish recovery."
    fail "Settings changed during verification. Changes made by setup were rolled back."
fi
if (( changed == 0 )); then say "The selected settings are already in place."; fi
if [[ "$edition" != mamp ]]; then
    say "MAMP PRO will generate its active configuration from these templates when its servers start."
fi
say "Restart your selected MAMP edition to load any updated configuration."
