# Shared by setup.sh and database.sh.

mamp_bundle_version() {
    local application
    case "$1" in
        mamp) application=/Applications/MAMP/MAMP.app ;;
        pro) application="/Applications/MAMP PRO.app" ;;
        *) return 1 ;;
    esac
    /usr/bin/plutil -extract CFBundleShortVersionString raw "$application/Contents/Info.plist" 2>/dev/null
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
