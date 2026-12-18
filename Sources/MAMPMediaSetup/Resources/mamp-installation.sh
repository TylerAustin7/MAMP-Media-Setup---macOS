# Shared by setup.sh and database.sh.

read_mamp_bundle() {
    local application="$1" expected="$2" info="$1/Contents/Info.plist" executable binary
    [[ -f "$info" && "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$info" 2>/dev/null)" == "$expected" ]] || return 1
    executable="$(/usr/bin/plutil -extract CFBundleExecutable raw "$info" 2>/dev/null)" || return 1
    [[ -n "$executable" && "$executable" != */* ]] || return 1
    binary="$application/Contents/MacOS/$executable"
    [[ -f "$binary" && -x "$binary" ]] || return 1
    /usr/bin/plutil -extract CFBundleShortVersionString raw "$info" 2>/dev/null
}

mamp_bundle_version() {
    case "$1" in
        mamp) read_mamp_bundle /Applications/MAMP/MAMP.app de.appsolute.MAMP ;;
        pro) read_mamp_bundle "/Applications/MAMP PRO.app" de.appsolute.mamppro ;;
        *) return 1 ;;
    esac
}

mamp_php_available() {
    [[ -f "$1/bin/php" && -x "$1/bin/php" && -f "$1/bin/php-config" && -x "$1/bin/php-config" ]]
}

mamp_version_supported() {
    [[ "$1" =~ ^([1-9][0-9]*)([.]|$) ]] || return 1
    # Single-digit releases below 7 are the only numeric releases excluded.
    [[ "${BASH_REMATCH[1]}" =~ ^([7-9]|[1-9][0-9]+)$ ]]
}

mamp_edition_supported() {
    local installed
    installed="$(mamp_bundle_version "$1")" && mamp_version_supported "$installed"
}

require_mamp_edition() {
    case "$1" in
        mamp)
            mamp_edition_supported mamp || { printf '%s\n' "MAMP 7.0 or later is required for this selection." >&2; return 1; }
            ;;
        pro)
            mamp_edition_supported pro || { printf '%s\n' "MAMP PRO 7.0 or later is required for this selection." >&2; return 1; }
            ;;
        both)
            require_mamp_edition mamp && require_mamp_edition pro
            ;;
        local)
            mamp_edition_supported mamp || mamp_edition_supported pro ||
                { printf '%s\n' "Install MAMP or MAMP PRO 7.0 or later to use the database tools." >&2; return 1; }
            ;;
        *)
            printf '%s\n' "Choose a MAMP installation." >&2
            return 1
            ;;
    esac
}
