# Hearthbox plan v2: clean up first, then back up, then make it searchable

Approved by Prasath on 2026-12-11 ("lets implement end to end"). Full page with mock-ups: https://claude.ai/artifact/ScPLFRcZTx2Zukh3CZniJw

## Problems found in 1.2.0
1. Choosing a backup drive only saves its path. Nothing starts, no status refresh, no message.
2. Three backup systems ("Backup drive", "Second backup place", backup pool). Once a pool drive is set, Back Up Now fills the pool and ignores the chosen drive.
3. Backups mirror the messy source folders, duplicates included. No per-kind (Photos/Videos/Documents) destinations.
4. The backup drive shows up under "Your folders" as if it were a source.
5. Thumbnails, faces, labels and text are stored per path, not per content: a photo with 3 copies is processed 3 times. All 13 jobs start as soon as a folder is listed.
6. A folder added from the sidebar isn't scanned until ⌘R.
7. No single place shows per-folder progress or overall file counts. Sidebar has ~22 places; Settings has 7 tabs.

## Guided setup (one window, 7 steps, resumable)
1. **Choose**: source folders/drives (tree, code projects skipped) + library folders for Photos, Videos, Documents (can be on different drives; free-space warning).
2. **Find**: list files with size, dates, EXIF date/place. No thumbnails. Result: "N files, X GB, in K folders" by kind and folder.
3. **Fingerprint**: SHA-256 per file + look-alike hash for photos. iCloud-only files matched by name+size, not downloaded. Time left per drive. The only heavy job before step 7.
4. **Duplicates**: exact copies, then near-copies. Grouped by **folder pair** with a suggested keeper; one-click "Accept all N suggestions" or "Review one by one". Nothing deleted: extras parked in Review, or counted as a backup copy if on another physical drive.
   Keeper rule: (1) already in library, (2) in a named folder rather than DCIM/Untitled, (3) original over edit/export, larger size, (4) on the Mac/SSD over an old drive, (5) oldest.
5. **Organize**: copy (or same-volume move, as in 1.2.0) one file per fingerprint into the library. Named folders stay whole as albums; only loose photos and camera dumps are sorted by year/event. Documents go to topic folders after To sort is checked. Every copy verified. Originals stay until step 6 is done. Preview before anything happens.
6. **Back up**: Backup 1 and Backup 2 (see below), copying the library, not the sources. After both are verified, offer "Clear old copies" for source folders (each file has 3 copies).
7. **Make searchable**: thumbnails, faces, quality/similar, labels, document text/OCR, AI sorting, dates, places, search: once per unique file, library copy only, never on old copies or backups.

## Backup redesign (replaces Backup drive, Second backup place and pool screens)
- Setup step 6 and Settings › Backup. Two cards: Backup 1, Backup 2. Each has a drive + three destination folders (Photos, Videos, Documents) with defaults `<Drive>/Hearthbox Backup/<Kind>`; each kind can be changed (even to another drive).
- Choosing a drive immediately shows "Needs X GB · Y GB free" and a **Start Backup N** button. Warn with a suggestion when it doesn't fit.
- Backup 1 and 2 must be on different physical drives (disk ID) and not the library's drive.
- Backups are never listed as sources and never scanned.
- Built on the 1.0.0 pool engine with each kind's folder as a fixed destination; copy, verify, versions and monthly re-check stay.
- Adopt existing copies: if an old folder on that drive holds the same files, move them into the Backup folders on that drive instead of copying.
- Options: back up automatically when plugged in; keep earlier versions; re-check monthly. After first run: "Last backup 2 hours ago · N files verified" / "Not plugged in for 9 days".

## Regular routine after setup
Watch the library and inbox folders (Downloads, Desktop, iPhone imports). Each new file: fingerprint → already have it? park → file into library → Backup 1 and 2 when plugged in → make searchable. Photos/videos filed straight away (date rule, named folders stay whole). Documents wait in To sort until confirmed; repeated confirmations can become an automation rule. Weekly line on Home ("This week: 312 new, 9 duplicates parked, Backup 1 two days old, Backup 2 not plugged in for 9 days"). Adding a folder later runs steps 2-6 for just that folder.

## Home view
- Totals strip: unique files + GB, photos, videos, documents, extra copies left.
- Now bar: "Step 5 of 7 · Copying Seagate into the library: 31,200 of 48,620" with meter and Pause.
- Source folders table: Files | Found | Fingerprint | Duplicates | In library | Old copies (becomes "Clear old copies" once all files are in library and both backups). Cell states: ✓, % ring, "46 to check", "waits", "not plugged in", "after backup".
- Library row: Backup 1 | Backup 2 | Thumbnails | Faces | Text | Search.
- Name search works from step 2; content search from step 7.

## Navigation
Sidebar: Home, Photos, Documents, Clean up (4 places). Home absorbs Today, Protection, One library, iCloud space, Your folders, History, Review. Photos chips: All · People · Places · Memories · Similar · Duplicates + albums from named folders. Documents chips: All · To sort · By person · Duplicates. Clean up: Free up space, Downloads and Desktop, Disk space, Keep it tidy rules. Search/Ask in toolbar. Settings: General, Backup, Privacy and AI (Background Work tab removed; stages decide what runs).

## Build order
- **1.3.0**: stage gate (only listing + fingerprints before setup is done); setup window steps 1-4, resumable; adding a folder starts its scan immediately (bug fix); duplicates by folder pair with keeper rule and accept-all, extras parked in Review; quick backup fix: choosing a drive shows space + Start, backup drive no longer listed as a source.
- **1.4.0**: step 5 organize (named-folder rule, preview); step 6 Backup 1/2 per-kind on the pool engine, old backup screens removed; backups copy the library only; "Clear old copies" at 3 verified copies; Home with stage columns and totals.
- **1.5.0**: step 7 per unique file on library copy only; regular routine; sidebar 4 places, Settings 3 tabs.

Keep existing index, thumbnails and faces; reuse work done for a duplicate on its library copy. Migrate existing settings (backup drive, second place, pool drives) into Backup 1/2.
