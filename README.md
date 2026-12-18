# MAMP Media Setup

A macOS utility for preparing MAMP and MAMP PRO PHP installations and working with local MySQL backups.

[GitHub source](https://github.com/TylerAustin7/MAMP-Media-Setup---macOS) · [Releases](https://github.com/TylerAustin7/MAMP-Media-Setup---macOS/releases) · [Changelog](CHANGELOG.md)

## Requirements

- A Mac with Apple silicon and macOS 26 or later.
- MAMP or MAMP PRO 7.0 or later. The app supports the standard installation paths.
- MySQL must be running to browse, restore, sync, or revert databases.
- Homebrew can install missing FFmpeg tools and Autoconf. Building GMP requires Autoconf and Apple’s command-line developer tools.

## PHP setup

Choose MAMP, MAMP PRO, or Both and select an installed PHP version. Select GMP, Imagick, FFmpeg and FFprobe, or 2 GiB uploads, then apply the changes. The app backs up configuration files before editing them. Restart the selected MAMP servers to load the new settings.

The upload option raises smaller global PHP limits to 2 GiB per file and 2112 MiB per POST. It preserves larger limits and an unlimited POST setting. Individual sites can still impose smaller limits. Standard MAMP setup checks upload and memory limits and uses the selected PHP-CGI executable to verify web timeouts. If verification fails, setup attempts to restore its private copies and leaves concurrent edits in place. Save open MAMP PRO templates before inspecting or applying changes. MAMP PRO generates its active configuration from the saved templates on server restart.

The PHP picker labels the installed default for each edition. Changing to a single edition selects its default when available. **Both** changes the selected PHP version in both editions. If their defaults differ, choose each edition separately to configure its own default. Individual MAMP PRO sites may use another PHP version.

## Database tools

Open **Database** in the menu bar or main window toolbar.

- **Restore Database** accepts a single MySQL-compatible `.sql` or `.sql.gz` dump. Choose a client, optional input encoding, client packet size, or foreign-key behavior, then choose a connection and database. The connection shows **Socket Path** and **TCP Port** together. Select **Socket** for a Unix socket or **TCP** for a loopback connection. **Start Restore** opens a confirmation before applying any change.
- **Sync Database** has independent **From** and **To** selectors. The source can be a local MySQL database, a SQL dump, or a SQL dump selected from a folder. The destination can be a local MySQL database or a new SQL output file. Connect to both servers separately when copying across local MySQL instances.
- **Schedule** runs one configured sync while the app stays open. The schedule and connection credentials are held in memory for that session. Use **Scheduled Sync** to cancel it before it runs.
- **New Database** lets you choose a name, encoding and collation. The database is created when you confirm the restore or sync.
- **Revert Restore** uses backups saved by this app for the matching MySQL server. Database replacement stages the dump first, saves the destination, and attempts automatic recovery if the final import fails. Pause other writes to the target during a restore or revert.
- **Cross-database foreign keys** can prevent a database from being dropped safely. Restore, sync and revert stop if MySQL reports another database referencing the destination. Choose a new database name to keep the existing relationships intact. MySQL only reports metadata visible to the connected account.

Replacement stops if staging creates no tables, views, routines, or events. A server with binary logging may also reject a trigger or stored function during staging (MySQL error 1419). The app leaves the destination and server policy unchanged in that case. Review the affected objects with the database administrator before retrying.

The Help menu contains the built-in guides. PostgreSQL and SQLite data need a MySQL-compatible export.

## XenForo friendly URLs

Open **Web Server → XenForo Friendly URLs**. Select the Apache edition and the XenForo root containing **index.php** and **htaccess.txt**, then choose **Configure Apache**. The app enables mod_rewrite and scopes .htaccess overrides to the chosen folder. It preserves an existing XenForo rewrite file, copies the shipped template when .htaccess is missing, or adds the vendor rewrite block after existing directives that lack rewrite rules. Existing custom rewrite rules need to be merged in their intended order.

For MAMP PRO, the app updates the persistent Apache HTTP and HTTPS templates. Restart Apache in MAMP PRO to regenerate the runtime configurations. For standard MAMP, the app validates the full Apache configuration and requests a reload when its Apache instance is running.

In XenForo Admin CP, open **Setup → Options → Search engine optimization (SEO)** and enable **Use full friendly URLs** after confirming that Apache serves a friendly route. Enter the site URL in the app to open that option group. Sites served by Nginx use the rewrite configuration in [XenForo’s friendly URL guide](https://docs.xenforo.com/manual/configuration/friendly-urls/).

## Backup & Restore

Open **Backup → Backup & Restore**, or use the external-drive button in the toolbar.

- **Create Backup** saves selected site folders, user database dumps, copies of PHP configuration files, and other files in a single unencrypted ZIP archive. Use **Save ZIP** to choose a new filename outside the folders you selected. Keep archives outside web document roots so visitors cannot download database dumps. Connect to the appropriate MAMP MySQL server to select databases. For an application-consistent backup, pause writes while the files and databases are copied.
- **Restore** opens a ZIP with **Open ZIP** or an older folder with **Open Legacy Folder**. It extracts only the index and the selected item into private temporary storage and verifies the selected item against the manifest before publishing it. New backups record POSIX file and directory permissions for restores to compatible filesystems. Replacing an existing document root keeps its root permissions and saves the original folder beside it. A restored folder can be registered as a new MAMP PRO site through its Automation interface.
- **Include encrypted MySQL username and password** appears after connecting and selecting a database. It stores the connected account, which can have privileges beyond the selected databases. Choose a distinct backup password of at least 12 characters and keep it separately. The app uses PBKDF2-HMAC-SHA256 with 600,000 iterations, a random salt per database, and AES-256-GCM to protect each login in the ZIP index. SQL dumps, site files, and other archive contents remain readable.
- **Unlock Login** fills the username and masked password for the selected database. Review the destination and click **Connect**. Unlocking does not create users, grant privileges, or change MySQL passwords. If the backup password is lost, use another valid MySQL login to restore the dump.
- **Database restore** uses the local MySQL connection and the app’s staging, replacement backup, and recovery workflow. Same-name imports and restores into another compatible database name are supported on the Mac. Use an account with privileges for the selected backup or restore operation.
- **PHP restore** applies portable values to a selected installed PHP version. Full source configuration is kept in the backup for reference. Runtime-specific paths, extension binaries and directives that load code are left for review on the destination.
- **iCloud Drive and USB** use macOS’s file picker. Select a folder in iCloud Drive or on an attached volume. Wait for the ZIP to finish downloading on the destination. exFAT works for a shared Mac and Windows drive.
- **Windows and other MAMP installations** can extract the ZIP and use the site files and SQL dumps with MAMP or MAMP PRO’s native tools. The backup includes a restore guide and an unmodified PHP configuration reference. Import SQL only from a backup you trust. The native Backup & Restore sheet runs on macOS.

Keep backups private. Site files can contain secrets and the SQL can contain user data. Links that stay inside a selected site are copied as normal files or folders. Links outside the site must be backed up separately. Recreate destination-specific MAMP host settings, certificates, database accounts, and dependencies on the other device.

### Cancellation and recovery

Choose **Cancel Operation** and wait for cleanup. Compression, exports and active MySQL statements may need to finish first. The app discards unfinished ZIPs and staged files. File and PHP replacements have a final commit point. Once committed, a late cancellation cannot undo them. Successful replacements retain a copy of the previous folder or PHP settings.

Database restore, sync and revert save a recovery point before writing. The app keeps a separate temporary copy for automatic recovery until the operation ends. Allow space for both copies on volumes without file cloning. If cancellation wins before the final commit, the app restores the previous database or removes a newly created database. A failed restore also attempts recovery. Pause other writers until the operation finishes. If the server goes offline, storage fails, or the process is forcibly terminated, automatic recovery may be impossible. Reconnect to the original server, inspect the destination and use **Database → Revert Restore** with the saved point if needed.

Unlocking a saved login temporarily fills the connection fields. Canceling or failing the restore returns the previous username and password to those fields and requires reconnection. This does not reset MySQL account passwords, change existing grants, or save a separate plaintext copy of a login in the recovery point.

See [Apple’s iCloud Drive instructions](https://support.apple.com/en-gb/guide/icloud/mm203b05aec8/1.0/icloud) and [MAMP’s Windows transfer guidance](https://documentation.mamp.info/en/MAMP-Windows/FAQ/).

## SSL Manager

Open **SSL → SSL Manager** or use the lock button in the setup toolbar.

- **MAMP:** Choose Apache or Nginx, enter a hostname and port, and select **Install and Verify HTTPS**. SSL Manager validates and backs up the configuration, reloads the selected web server, and checks the served certificate over loopback. The default URL is **https://localhost:8443**. Use **Restart and Verify HTTPS** for an existing managed listener. **Remove Managed HTTPS** also removes the associated system trust entry after macOS administrator approval.
- **Trust for all Mac users:** Use **localhost** or a local **.localhost**, **.test**, or **.local** name. After macOS administrator approval, the app adds a name-constrained development CA certificate to System Keychain for TLS, issues the site certificate, and discards the CA signing key. The root-owned server key is readable by the account that installed it. Other users can open the running site without receiving a copy of that key. Custom names need a local DNS mapping. For FileVault’s Safari-only guest session, Apple limits access to the encrypted system. [Apple Guest User settings](https://support.apple.com/en-mo/guide/mac-help/mh15600/mac)
- **MAMP PRO → New HTTPS Site:** MAMP PRO creates the site and manages its certificate through the vendor’s SSL system. In versions that expose individual server controls, select Apache or Nginx to restart it from SSL Manager. MAMP PRO 7.6 uses its own window to restart the stack. [MAMP PRO Automation](https://documentation.mamp.info/en/MAMP-PRO-Mac/How-to/Automation/)
- **MAMP PRO → Existing Site Certificate:** SSL Manager can create and install a trusted identity for the host. Select the resulting certificate and key under **Sites → SSL** to attach them to the existing site. [MAMP PRO SSL settings](https://documentation.mamp.info/en/MAMP-PRO-Mac/Sites/Site/SSL/)
- **Certificate Only:** Creates a development identity without editing a web server configuration. With all-users trust off, certificates are self-signed and stored under your user’s Application Support folder.

### Safari and Edge

The **MAMP Local HTTPS** extension opens a local development URL, remembers your local host and HTTPS port, and can preserve the path of your current local page. macOS manages HTTPS trust. Browsers verify certificates and profiles control their extension settings. [Microsoft Edge certificate verification](https://learn.microsoft.com/en-us/deployedge/microsoft-edge-security-cert-verification)

- **Safari:** Use **SSL Manager → Browser Extensions → Open Safari Extension Settings** and enable the embedded signed extension in the profile where you want to use it. [Apple Safari extension instructions](https://developer.apple.com/documentation/safariservices/running-your-safari-web-extension)
- **Edge:** Choose **Show Edge Extension Folder** in SSL Manager. In Edge, open **Manage extensions**, enable **Developer mode**, select **Load unpacked**, and choose the shown folder. [Microsoft Edge extension instructions](https://learn.microsoft.com/en-us/microsoft-edge/extensions/getting-started/extension-sideloading)

## Homebrew

Open **Homebrew → Check for Homebrew Updates** to compare the installed version with the latest official Homebrew GitHub release. The app downloads the official `Homebrew.pkg`, checks its SHA-256 digest, Developer ID Installer signature, and Apple notarization, then offers **Open Installer**. Complete the installation in the macOS Installer and select **Check Again** to refresh the installed version.

## Settings

Open **Settings** with **⌘,** or the toolbar gear. Choose System, Light, or Dark to change appearance immediately. Set the preferred MAMP edition for the next launch and the default location for the next Backup & Restore session. These choices do not modify either server installation.

Under **Software Updates**, check now or enable daily, weekly, or 30-day checks. Automatic downloads and installation are optional and require automatic checks. Turning checks off also turns off automatic downloads.

Under **Settings → Notifications → Enable push notifications**, grant macOS permission to register this Mac with Apple Push Notification service. The app refreshes registration at launch and keeps the device token in memory. **Copy APNs Device Token** is available after registration for use with Apple’s Push Notifications Console or a trusted provider. The app never uploads this token automatically. The development build uses the APNs development environment. Distribution requires a matching production provisioning profile.

Separately, opt in to macOS alerts for software updates, backups and exports, or restores and syncs. macOS asks for permission when you first enable alerts. Notifications are generated on this Mac while the app runs. No backup paths, database names, or credentials are sent to a server.

### Remaining limitations

Remote push notifications require an APNs provider. The optional command-line sender in `script/send_push.swift` runs on a trusted Mac outside the app. It sends one alert on demand. There is no hosted service, automatic token upload, or automatic forwarding of local events.

1. Run `swift script/send_push.swift --self-test` to check request signing offline with a temporary key.
2. On the provider Mac, set `APNS_TEAM_ID`, `APNS_KEY_ID`, and `APNS_KEY_FILE` in the provider environment. Use the path to an Apple APNs signing key for this app. Keep the private key and device token outside the repository and app bundle, readable only by the provider account.
3. Supply the current token as one line on standard input, for example `swift script/send_push.swift sandbox update < "$HOME/.config/mamp-device-token"`. Choose `sandbox` for a development entitlement or `production` for a production entitlement. Valid events are `update`, `backup`, `restore`, `canceled`, and `failed`. A successful request means Apple accepted the alert. Delivery still depends on device settings and connectivity.

## App updates

Use **MAMP Media Setup → Check for Updates**. The app uses [Sparkle](https://sparkle-project.org/) for release notes, download progress, archive verification, extraction, and install-and-relaunch. Automatic checks and installations are off by default and can be enabled using Sparkle’s update controls.

The app expects the signed `appcast.xml` asset on the repository’s latest public GitHub release. Updates must have the same app identity and a higher build number. The app verifies the signed feed and update archive before extraction. Version 1.11 and later require Apple silicon. Sparkle checks the architecture requirement before offering the update.

### Preparing a release

1. Build the Release configuration of `MAMP Media Setup.xcodeproj`. Use Developer ID signing and notarization for distribution through GitHub so Gatekeeper can accept the downloaded app.
2. Run the command below with the Release app, the Sparkle 2.11.0 tools directory, and an empty output directory. The Sparkle private key stays in the publisher’s login Keychain under `dev.tyleraustin.mamp-media-setup`.
3. Publish both outputs as assets on the GitHub release tagged `v<version>`.

```sh
./script/prepare_release.sh "/path/to/MAMP Media Setup.app" "/path/to/Sparkle/bin" "/path/to/empty-output"
```

The script verifies that the generated signed appcast contains the app’s bundle identifier. Enable SURequireFeedBundleIdentifier in the app only after the published feed includes that identifier. Older feeds lack this field and would be rejected.

The script produces the archive and signed appcast locally. It has no publishing step.

## Build from source

Open `MAMP Media Setup.xcodeproj` in Xcode, select a development team under **Signing & Capabilities**, and run the **MAMP Media Setup** scheme on **My Mac**. Xcode resolves Sparkle 2.11.0 and ZIPFoundation 0.9.21. The macOS deployment target is 26.0. The Xcode target uses U.S. English (en-US) and the Localizable and InfoPlist string catalogs. Manage the app icon and MediaAccent color in AppMetadata/Assets.xcassets.

## Integration checks

Run these from the project root on a Mac with both editions installed. The configuration checks read installed defaults and use temporary files. The database checks initialize disposable MySQL instances with private Unix sockets and TCP disabled. They require the corresponding bundled MySQL binaries.

```sh
swift test
bash Tests/configuration-integration.sh
bash Tests/database-integration.sh 57
bash Tests/database-integration.sh 80
```

## iCloud Drive folder

Select **Backup → Backup & Restore → iCloud Drive** to use **iCloud Drive/MAMP Media Setup**. The app creates the folder on demand, adds a Finder folder icon with the app badge, and preserves an existing custom icon. The folder is the default destination for new backups and the starting point for opening a backup. You can still choose another folder. Creating the folder does not upload a backup. Wait for Finder to finish syncing before restoring on another Mac.

## Enhanced Security

The Xcode app and Safari extension builds enable Enhanced Security. The app uses version 2 runtime protections and keeps Apple Events access for MAMP PRO. The main executable excludes pointer authentication because the bundled Sparkle binary lacks an arm64e slice. The extension can include arm64e alongside arm64. Recheck the Sparkle architectures when upgrading it.

Restore and sync compare the names and types of tables, views, routines, events and triggers between staging and the destination. A mismatch triggers recovery from the saved restore point. This check does not compare individual rows.
