# MAMP Media Setup

A macOS utility for preparing MAMP and MAMP PRO PHP installations and working with local MySQL backups.

[GitHub source](https://github.com/TylerAustin7/MAMP-Media-Setup---macOS) · [Releases](https://github.com/TylerAustin7/MAMP-Media-Setup---macOS/releases) · [Changelog](CHANGELOG.md)

## Requirements

- macOS 26 or later.
- MAMP or MAMP PRO 7.0 or later. The app supports the standard installation paths.
- MySQL must be running to browse, restore, sync, or revert databases.
- Homebrew is required for PHP and media setup. Apple’s command-line developer tools are needed if GMP must be built.

## PHP setup

Choose MAMP, MAMP PRO, or Both and select an installed PHP version. Select GMP, Imagick, FFmpeg and FFprobe, or 2 GiB uploads, then apply the changes. The app backs up configuration files before editing them. Restart the selected MAMP servers to load the new settings.

## Database tools

Open **Database** in the menu bar or main window toolbar.

- **Restore Database** accepts a single MySQL-compatible `.sql` or `.sql.gz` dump. Choose a client, optional input encoding, client packet size, or foreign-key behavior, then choose a connection and database. The connection shows **Socket Path** and **TCP Port** together. Select **Socket** for a Unix socket or **TCP** for a loopback connection. **Start Restore** opens a confirmation before applying any change.
- **Sync Database** has independent **From** and **To** selectors. The source can be a local MySQL database, a SQL dump, or a SQL dump selected from a folder. The destination can be a local MySQL database or a new SQL output file. Connect to both servers separately when copying across local MySQL instances.
- **Schedule** runs one configured sync while the app stays open. The schedule and connection credentials are held in memory for that session. Use **Scheduled Sync** to cancel it before it runs.
- **New Database** lets you choose a name, encoding and collation. The database is created when you confirm the restore or sync.
- **Revert Restore** uses backups saved by this app for the matching MySQL server. Database replacement stages the dump first, saves the destination, and attempts automatic recovery if the final import fails. Pause other writes to the target during a restore or revert.

The Help menu contains the built-in guides. PostgreSQL and SQLite data need a MySQL-compatible export.

## Homebrew

Open **Homebrew → Check for Homebrew Updates** to compare the installed version with the latest official Homebrew GitHub release. On Apple silicon, the app downloads the official `Homebrew.pkg`, checks its SHA-256 digest, Developer ID Installer signature, and Apple notarization, then offers **Open Installer**. Complete the installation in the macOS Installer and select **Check Again** to refresh the installed version.

On Intel, the menu still checks versions. Use the [official Homebrew installation guide](https://docs.brew.sh/Installation) for setup on that architecture.

## App updates

Use **MAMP Media Setup → Check for Updates**. The app uses [Sparkle](https://sparkle-project.org/) for release notes, download progress, archive verification, extraction, and install-and-relaunch. Automatic checks and installations are off by default and can be enabled using Sparkle’s update controls.

The app expects the signed `appcast.xml` asset on the repository’s latest public GitHub release. Updates must have the same app identity and a higher build number. The app verifies the signed feed and update archive before extraction.

### Preparing a release

1. Build the Release configuration of `MAMP Media Setup.xcodeproj`. Use Developer ID signing and notarization for distribution through GitHub so Gatekeeper can accept the downloaded app.
2. Run the command below with the Release app, Sparkle’s tools directory, and an empty output directory. The Sparkle private key stays in the publisher’s login Keychain under `dev.tyleraustin.mamp-media-setup`.
3. Publish both outputs as assets on the GitHub release tagged `v<version>`.

```sh
./script/prepare_release.sh "/path/to/MAMP Media Setup.app" "/path/to/Sparkle/bin" "/path/to/empty-output"
```

The script produces the archive and signed appcast locally. It has no publishing step.

## Build from source

Open `MAMP Media Setup.xcodeproj` in Xcode, select a development team under **Signing & Capabilities**, and run the **MAMP Media Setup** scheme on **My Mac**. Xcode resolves Sparkle 2.10.1. The macOS deployment target is 26.0.
