# Changelog

## Unreleased · 2026-12-18

- Check for foreign keys from other databases before replacing or reverting a MySQL database. Preserve relationships within the destination and distinguish database names that differ by an accent.
- Postpone Sparkle relaunch requests during active transfers and configuration changes. Recheck local alert preferences and remote push consent before showing foreground notifications.
- Keep scheduled database operations from overlapping backups. Report skipped SQL exports under backup notifications and preserve the result of any transfer already running.
- Extract selected ZIP files directly into private restore staging and verify each file before replacement. Check the destination before extraction and allow cancellation while opening large backup indexes.
- Verify MAMP upload time limits with the selected PHP-CGI runtime. Check required configuration files before installing tools and reject unsaved MAMP PRO settings during inspection.
- Recheck unchanged configuration files and newly installed settings before reporting success. Roll back from private originals even if someone edits the visible backup.
- Clear stale inspection results when the target changes and ignore invalid or duplicate discovery entries. Use the newest installed PHP when a single edition has no recognized default.
- Keep an independent recovery copy for active database transfers so editing a saved restore point cannot prevent automatic rollback. Verify the saved copy before changing the destination.
- Show the destination server and account when reviewing database operations. Recheck the selected connection before writes and prevent a refresh from reusing changed credentials on the old endpoint.
- Preserve Apache and nginx line endings during HTTPS setup and removal. Reject edits to staged configurations and use the original in-memory configuration for automatic rollback.
- Recheck existing XenForo rewrite rules during installation, reject incomplete rewrite sections and avoid duplicate directory rules in Windows-formatted MAMP PRO templates.
- Recheck standard PHP settings and MAMP PRO templates before saving a ZIP. Verify the selected archive index before filling saved MySQL credentials and preserve the previous login when switching items.
- Confirm the full restore destination and reset replacement permission when it changes. Check the restored folder again before registering a site with MAMP PRO.
- Keep higher PHP upload limits and unlimited POST settings. Report global PHP settings separately from site overrides and roll back standard MAMP setup when PHP loads the wrong configuration or disables uploads.
- Keep database selections distinct when names look identical but have different UTF-8 encodings. Stop backup if a selected database disappears and clear stale connections when MAMP installations become unavailable.
- Preserve quoted Apache FastCGI paths when adding FFmpeg. Handle empty PHP directory restrictions and skip the PATH hook when PHP disables environment access.
- Restore the PHP upload switch while preserving local comments, line endings and per-site settings. Recheck pending MAMP PRO template edits before publishing and limit Apache validation to 30 seconds.
- Restore large quoted MySQL values without losing later schema references. Preserve table names in three-part column references and reject unfinished quoted values and comments.
- Recheck the selected backup item before publishing a restore, including empty sites. Stop if a different archive has replaced the one you opened.
- Back up the current MAMP PRO PHP template and block unsaved template changes. Check the selected MySQL schemas and connection before exporting.
- Verify MAMP and MAMP PRO bundle identifiers and executables during discovery. Skip incomplete PHP toolchains and refresh the default PHP selection for Both.
- Use the selected source account for database sync even when both accounts connect to the same server. Stop MySQL clients from reconnecting during an interrupted transfer.
- Match SQL export filenames to their compression format and reject empty, mislabeled, or damaged gzip copies before publication.
- Preserve decimal values when restoring a dump from a database with a numeric name.
- Recheck the selected database restore point before reverting and import a verified private copy. Reject changed records and damaged SQL before replacing data.
- Keep higher PHP memory and timeout limits and custom form field limits during upload setup. Recognize nginx HTTP blocks with the opening brace on a separate line.
- Check MAMP PRO template paths and unsaved edits during friendly URL setup. Preserve nested XenForo rules and stop when a merge is ambiguous.
- Limit Apache and nginx configuration checks in SSL Manager and friendly URL setup to 30 seconds.
- Cancel backup, restore, sync and revert operations at safe checkpoints. Keep incomplete archives private and recover the previous MySQL destination if cancellation occurs after writing begins.
- Restore earlier login fields when an archive login is abandoned or a restore fails. Verify database recovery and account access on isolated MySQL 5.7 and 8.0 servers.
- Add a standalone APNs sender with offline signing tests and explain the provider requirement in notification settings.
- Keep ZIP backups outside selected source folders, including destinations reached through a symbolic link.
- Follow changed PHP defaults on refresh when the previous default was selected. Recheck MAMP PRO templates during PHP restore to protect unsaved edits and reject linked template folders.
- Clear a previously unlocked password on a failed retry, discard stale MySQL catalog results, and verify restored objects using the exact database name.
- Test repeated MAMP PRO setup in a disposable home directory and check that database operations reject mismatched editions and changed servers.
- Check MAMP and MAMP PRO installations and PHP defaults separately. Preserve site-specific Apache and nginx upload limits and check for unsaved PRO templates before applying changes.
- Create ZIP backups and verify file sizes and checksums before publishing. Open older backups and clear stale restore selections when an archive fails validation.
- Optionally include an encrypted database login with a MySQL dump. The passphrase protects the login only. SQL and site files remain readable in the ZIP.
- Add iCloud Drive backup support, appearance and update settings, notification preferences, US English localization, and an asset catalog.
- Update Sparkle and ZIPFoundation integration, harden configuration locking, and add integration tests for server settings, archives, and MySQL transfers.

## 1.12 · 2026-12-14

- Split large portable backup indexes into smaller files so multiple sites can share one backup. Restores still open earlier backup formats.
- Preserve file and directory permissions in new backups. Verify file sizes and checksums before publishing a restore, and preserve the original folder during replacement.
- Reset the restore destination and replacement choice when opening another backup. Keep the last valid backup available if validation fails.
- Improve large MySQL transfers with streamed exports and compressed imports, background SQL file copying, and fewer temporary copies. Discard failed exports and reject damaged imports during staging.
- Recheck the MySQL server and destination before replacing data, follow the server’s database-name case rules, verify recovery dumps, and make scheduled sync cancellation reliable.
- Let PHP inspection and upload setup run without Homebrew. Preserve site-specific PHP limits and concurrent configuration edits, and bound Nginx validation time.
- Confirm the managed HTTPS listener has stopped before removing its trust entry. Keep the browser extension usable when access to the active tab or saved preferences is denied.
- Reverify the Homebrew package before opening it in macOS Installer. Defer Sparkle startup until the main window is active and avoid stripping signed embedded binaries during the copy phase.

## 1.11 · 2026-12-03

- Require a Mac with Apple silicon for the app and its Safari extension.
- Mark the Sparkle update as Apple silicon-only so earlier versions on Intel Macs skip it.
- Show the Apple silicon requirement in Help and simplify the Homebrew updater for supported Macs.

## 1.10 · 2026-12-03

- Signed MAMP Media Setup and its Safari extension with Developer ID for distribution outside the Mac App Store.
- Added Apple's notarization ticket to the app distributed through GitHub and Sparkle.

## 1.9 · 2026-12-03

- Published the XenForo friendly-URL setup for Apache, including site-specific .htaccess support and preservation of existing rules.
- Included local HTTPS certificate setup, system trust, server reload and verification, and Safari and Microsoft Edge integration.
- Included portable site, MySQL, and PHP backups with iCloud Drive and external-drive support.
- Kept the Homebrew and application update checks available from the menu bar.

## 1.8 · 2026-12-03

- Added XenForo friendly-URL setup for Apache in MAMP and MAMP PRO.
- Added mod_rewrite and site-scoped .htaccess setup with backups and preservation of existing XenForo rules.

## 1.7 · 2026-12-03

- Added optional macOS system-trusted local TLS identities with protected server keys.
- Added automatic MAMP web server reload, HTTPS certificate verification, and configuration recovery.
- Added the embedded Safari web extension and a shared Microsoft Edge extension.

## 1.6 · 2026-12-03

- Added portable site, database, PHP, and file backups for MAMP and MAMP PRO.
- Added verified item restore, database recovery points, and rollback copies for existing folders and PHP settings.
- Added iCloud Drive and external-drive selection and included cross-platform restore instructions.

## 1.5 · 2026-12-03

- Added SSL Manager for creating local development certificates and configuring MAMP Apache and Nginx HTTPS with validation, backups, and removal.
- Added native MAMP PRO HTTPS site creation and certificate generation for existing MAMP PRO sites.

## 1.4 · 2026-11-30

- Show Socket Path and TCP Port together in the database connection form.
- Require Homebrew for PHP and media setup and show its detected version in System Requirements.
- Add Homebrew version checks, download progress, and Apple Installer handoff for the official signed and notarized GitHub package.

## 1.3 · 2026-11-30

- Refined the Restore Database, Sync Database, and New Database sheets.
- Added restore options for input encoding, client packet size, and foreign-key checks.
- Added independent sync endpoints, SQL folder browsing, file export, and one-time scheduling while the app is open.
- Added signed in-app update checks, release notes, download progress, extraction, and install-and-relaunch through Sparkle.
- Added the GitHub source link and release preparation instructions.

## 1.2 · 2026-11-30

- Wired Help, How To, and System Requirements into the Help menu.
- Added the app icon, copyright, and developer website metadata.
- Set the minimum to macOS 26 and MAMP or MAMP PRO 7.0.

## 1.1 · 2026-11-30

- Added local MySQL restore, sync, and revert, with staging, backups, and automatic rollback.
- Added Database and Help menu actions.

## 1.0 · 2026-11-30

- Added PHP setup for MAMP and MAMP PRO with GMP, Imagick, FFmpeg, FFprobe, and 2 GiB uploads.
