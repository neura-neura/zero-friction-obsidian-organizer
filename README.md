# Zero-Friction Obsidian Organizer

This package converts an existing Obsidian vault into a low-decision capture system while preserving the original information and creating a fully verified backup first.

The user-facing rule after migration is simple:

> Think of something -> press Ctrl+N or Cmd+N -> write -> close the note.

## What it creates

- `Inbox`: the default location for every manually created note and daily note.
- `Archive`: previous category folders and former loose root files.
- `_System`: templates, attachments, Bases views, migration reports, and the migration state record.
- `Zero-Friction Home.md`: a short home page with recent-note and Inbox views.
- Timestamp note names in the form `YYYY-MM-DD HHmmss`.
- A minimal automatic `created` date property.

Every folder and file created by the organizer uses an English name. Existing user file and folder names are preserved exactly. The organizer does not attempt to translate or semantically rename personal content because doing so would be unsafe and could break references.

Obvious existing capture folders such as `Quick Notes`, `Capture`, `Fleeting Notes`, and `Daily Notes` are moved intact under `Inbox`. Their contents and names are not flattened or renamed.

## Safety guarantees

The organizer will not begin the migration unless all preflight checks pass.

It:

1. Requires every Obsidian window to be closed.
2. Rejects vaults containing symbolic links, junctions, or other reparse points.
3. Checks write access and available backup space.
4. Inventories all files, empty directories, settings, plugin path dependencies, and internal links.
5. Simulates every move and link rewrite before changing anything.
6. Stops if a currently working internal link would break.
7. Creates a sibling mirror backup, intentionally not a ZIP, to preserve Unicode names and empty directories reliably.
8. Verifies the backup by exact relative path, byte length, SHA-256 hash, and empty-directory list.
9. Verifies the migrated vault again after all changes.
10. Automatically restores and verifies the backup if a post-backup migration step fails.
11. Performs no downloads, uploads, network requests, software installation, or administrator-level changes.

Link preservation covers Obsidian wikilinks and embeds, inline Markdown links (including optional titles), reference-style Markdown destinations, local HTML `href`/`src` attributes, headings, and query suffixes. Link-looking examples inside fenced code, inline code, HTML comments, and HTML `pre`/`code` elements are left as literal examples. Existing unresolved links are also left unchanged.

The organizer never intentionally deletes an original note or attachment. Existing broken links are preserved, but they are not counted as migration failures because they were already broken before the run.

## Requirements

- Windows 10 or Windows 11.
- A current Obsidian release that includes the core Unique Note Creator, Templates, Daily Notes, and Bases features. The organizer enables these core features automatically.
- Windows PowerShell 5.1 or later. It is included with supported Windows installations.
- Enough free space beside the vault for one complete mirror backup plus 100 MB.
- No administrator rights, Python installation, Git installation, or community plugin is required.

## Before running

1. Close every Obsidian window.
2. Pause any file-sync application that is actively writing to the vault, such as OneDrive, Dropbox, Syncthing, or a third-party Obsidian sync plugin.
3. Keep the vault on a stable local drive for the duration of the run.
4. Run the dry run first.

External programs or browser extensions may depend on a specific folder without recording that dependency inside the vault. The organizer cannot discover external configuration stored elsewhere on the computer. If an external tool writes to a top-level vault folder, keep that folder in place using the keep file described below.

## Recommended procedure

Open Command Prompt in this package folder and run:

```bat
Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Your\Vault" /DRY-RUN
```

Review the displayed `MOVE` and `KEEP` lists.

If the plan is correct, run:

```bat
Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Your\Vault"
```

Type the exact word `MIGRATE` when prompted.

For unattended use after a successful dry run:

```bat
Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Your\Vault" /YES
```

To audit an already migrated vault without changing it:

```bat
Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Your\Vault" /VERIFY
```

To restore the exact pre-migration backup recorded by the organizer:

```bat
Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Your\Vault" /RESTORE
```

The restore command first creates and verifies a sibling emergency snapshot of the current migrated vault. It then verifies the recorded backup against its saved file count and manifest hash, restores it, and verifies the restored vault again.

You can also copy the BAT file into the vault root and run it without supplying a path. Supplying the explicit path is recommended because it leaves no tool file in the vault.

## Keeping functional folders at the top level

The organizer automatically keeps these folders at the top level:

- `.obsidian`, `.trash`, and other hidden folders.
- `Inbox`, `Archive`, and `_System` if they already exist.
- A folder referenced by a community plugin JSON setting.
- A folder referenced by an Obsidian Canvas file.
- A folder named inside an Obsidian Base query.
- A folder containing notes with a `created_with` property, which usually indicates an external capture integration.
- A large structured collection containing at least two immediate subfolders and at least ten Markdown notes.
- Every existing top-level folder and root file when the vault is also detected as a software project. Capture defaults are still installed, but the project layout is not reorganized.
- The folder containing the running BAT file when the BAT is stored inside the vault.

To keep any additional top-level folder, create this plain-text file in the vault root:

```text
.zero-friction-keep-folders.txt
```

Enter one exact top-level folder name per line:

```text
# External capture destinations
University
YouTube Notes
Work Projects
```

Blank lines and lines beginning with `#` are ignored. Only existing top-level folder names are accepted.

Alternatively, place `Zero-Friction-Obsidian-Organizer.keep.txt` beside the BAT file with the same content.

## Resulting workflow

After a successful run:

1. Restart Obsidian.
2. Open `Zero-Friction Home.md`; the organizer normally makes it the startup note when a Markdown tab already exists.
3. Press `Ctrl+N` on Windows/Linux or `Cmd+N` on macOS.
4. Write the note and close it.

The note is automatically created in `Inbox`. It does not need to be moved, tagged, renamed, or processed later. Inbox is allowed to remain full indefinitely.

Use the Quick Switcher when you remember part of a title and global search when you remember a word from the content.

## Backup location

The verified backup is created beside the vault, not inside it:

```text
VaultName.backup-before-zero-friction.YYYYMMDD-HHMMSS
```

Example:

```text
My Notes.backup-before-zero-friction.20260812-204500
```

If a folder with that exact timestamp already exists, the organizer appends `.2`, `.3`, and so on instead of overwriting it.

Do not delete this backup until you have opened Obsidian, created a test note with `Ctrl+N`, opened several old notes and attachments, and confirmed that any external capture tools still use the intended folders.

## Manual restoration

Automatic restoration is attempted whenever a post-backup step fails. If you later decide to revert manually:

1. Close Obsidian and pause sync tools.
2. Rename the migrated vault folder so it remains recoverable.
3. Copy the verified sibling backup folder back to the original vault name.
4. Open the restored folder as the vault.

Do not merge the migrated vault and backup manually. Keep them as separate folders until the restored copy has been checked.

Prefer the built-in `/RESTORE` command when the migration state file and recorded backup are both available.

## Repeat runs

The organizer writes `_System/zero-friction-state.json` only after every validation succeeds. A repeat run detects this state, verifies that its managed files still exist, reports the recorded backup, and exits without creating another backup or reorganizing the vault again.

## Verifying the downloaded package

`SHA256SUMS.txt` records the expected SHA-256 hashes for the BAT file and this README. To verify the executable in PowerShell, run:

```powershell
Get-FileHash -Algorithm SHA256 ".\Zero-Friction-Obsidian-Organizer.bat"
```

The displayed hash must match the BAT entry in `SHA256SUMS.txt`. A mismatch means the file changed after this release was packaged; obtain a fresh trusted copy before running it.

## Validation performed for version 1.0.0

The release package was checked with the Windows PowerShell 5.1 parser and exercised on disposable vault copies. The tests covered:

- Dry-run behavior with no persistent mutation and no backup creation.
- Full migration of a mixed-content 123-file vault copy.
- Unicode paths, UTF-8 files with and without a byte-order mark, binary attachments, and empty folders.
- Wikilinks, embeds, Markdown links, reference-style links, HTML local paths, headings, aliases, and existing unresolved links.
- Plugin, Canvas, Base, structured-collection, external-integration, and software-project preservation rules.
- Exact backup comparison by path, size, SHA-256 hash, and empty-directory inventory.
- Managed settings, hotkeys, generated files, and JSON validity.
- Repeat-run idempotency, `/VERIFY`, and `/RESTORE`.
- Deliberately injected failures after the first move and after the restore copy, followed by exact automatic rollback verification.

These tests reduce foreseeable risk but do not replace the dry run for each vault, because external applications can store path dependencies outside Obsidian.

## Exit codes

- `0`: completed successfully, dry run passed, help displayed, or an already migrated vault passed its state check.
- `1`: stopped before mutation, or an error occurred and rollback could not be verified.
- `2`: a post-backup error occurred and the automatic rollback completed and was verified.
- `3`: the user cancelled at the confirmation prompt.

## Important scope limit

No universal organizer can infer the meaning of every personal folder or inspect configuration stored outside the vault. This tool therefore favors preservation:

- It moves folders intact instead of flattening them.
- It preserves all existing names.
- It auto-keeps likely integrations and large structured collections.
- It provides an explicit keep file.
- It performs a dry run and full backup before mutation.

The system optimizes capture defaults without requiring a permanent tagging discipline, an empty Inbox, weekly processing, Dataview, QuickAdd, or a large property schema.

## License

This project is released under the MIT License. See `LICENSE`.
