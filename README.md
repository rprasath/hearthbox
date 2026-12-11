# Hearthbox

A native Mac app that organizes personal photos and documents and keeps two copies of everything.

## Install

1. Download **Hearthbox-x.y.z.dmg** (or the `.zip`) from the
   [latest release](https://github.com/rprasath/hearthbox/releases/latest).
2. Open the disk image and drag **Hearthbox** onto **Applications**.
3. The first time only: in Applications, **right-click Hearthbox > Open**, then click **Open** again.
   If macOS only offers to move it to the Trash, click **Done**, then open
   **System Settings > Privacy & Security**, scroll to Security and click **Open Anyway** next to Hearthbox.

Or, in Terminal, clear the download flag once and open it normally:

```sh
xattr -dr com.apple.quarantine /Applications/Hearthbox.app
```

Why the extra step: Hearthbox is free and open source and is signed *ad hoc*, not with a paid Apple Developer ID,
so it is **not notarized** and macOS asks you to confirm it once. Requires macOS 14 or later (Apple Intelligence
features need macOS 26, face grouping macOS 27).

**Updates**: Hearthbox checks GitHub for a new release once a day (Settings > General to turn it off; it sends
nothing about you) and **Hearthbox > Check for Updates…** checks now. To update, download the new version and
replace the app in Applications; your library and settings are kept.

The sidebar: **Today** and **Search** (⌘F) at the top, then collapsible sections (remembered, like the selected row):
**Photos** (Library, People on macOS 27+, Memories, Places, Similar shots, Duplicates), **Documents** (All documents,
To sort, By person, Duplicates), **Mac Cleanup** (Free up space, Downloads & Desktop, Disk space) and **Safety & Setup**
(Backup, Automations, Review, History, Your folders). Background work and its Pause/Resume stay at the bottom.
**Settings** (⌘,) holds every option: General, Automations, AI & Search, Backup, Privacy and Review.

- **Today**: the first screen. One card for each thing worth doing (documents to sort, space in duplicates, similar
  shots, what is parked in Review, how old the last backup is, files only in iCloud), each with one button.
- **Folder watching**: while Hearthbox runs it watches your folders (FSEvents), so new, changed, renamed and
  deleted files reach the library within seconds, without Scan Folders Now (⌘R). Pausing background work pauses
  watching; resuming catches up on what changed meanwhile.
- **Automations** (Safety & Setup): rules for new files in your inbox folders (Downloads and Desktop to begin
  with, plus an optional `~/Hearthbox Inbox`). Built in: documents the AI is sure about go to their topic folder
  with the clear name; screenshots older than 14 days and installers older than 30 days go to Review. Your own
  rules match the name, extension, text inside and age. Every rule starts in **Suggest** mode (the matches wait
  on the Automations screen, on Today and in To sort); **Automatic** is turned on per rule, after a confirmation.
  Automatic changes are one History entry each ("Automation: Filed 3 documents") that Undo puts back. Files changed
  in the last minute and partial downloads (`.crdownload`, `.part`, `.download`) are never touched.
- **Apple Photos library** (optional, read-only): turn it on in setup or Settings > General and macOS asks once.
  Library gets a Folders / Apple Photos switch, Places shows Photos pins and Search an "In Apple Photos" section,
  each with a Photos badge and Open in Photos. Folder photos already in Photos (same date, size and picture) are
  offered for Review. Hearthbox never changes the Photos library and never downloads originals from iCloud.
- **Menu bar**: what background work is doing (Pause/Resume), the last backup with Back Up Now, what needs you,
  and Open Hearthbox. Optionally it keeps running there when the window is closed, so watching carries on.
- **Notifications** (macOS asks the first time): backup finished or failed, an automation filed files, and a
  reminder when the last backup is over a week old and the drive isn't plugged in. Each can be turned off.
- **Drag and drop**: drag photos out of the grid (every selected one), search results and document lists to Finder,
  Mail or Messages. Drop files or folders on the window or the Dock icon to **sort them into the library** (after the
  plan preview). Drop photos on one of your albums in Memories to add them.
- **Finder**: select files or folders, then **Services > Sort with Hearthbox**, or **Open With > Hearthbox**: both
  open the plan preview for sorting them in.
- **Setup** in two steps: choose folders (macOS's privacy prompts are explained before they appear, and a folder
  macOS refused shows how to allow it), then see what the quick scan found and choose how to organize.

- **Photos** (like Apple Photos): **Years** shows big cover cards (the best photo, counts, top places); click to
  drill into **Months**, then **Days**, with a back crumb; or see **All Photos**. Pinch, ⌘+/⌘− or the slider for
  3–15 photos per row (the photo under the pointer stays put). Long months and days collapse to one row with
  "Show all N" (remembered). A timeline down the right edge jumps through time. Square or whole-photo tiles.
  Filters: Everything, Photos, Videos, Favorites, Screenshots, People. Click/⇧/⌘/drag to select; a floating bar
  offers Favorite, Add to album and Move to Review. Space opens Quick Look; Delete moves to Review (after the
  preview). The viewer zooms (pinch, double-click for 100%), pans, moves with arrows or swipes, plays videos, has a
  favorite heart (.) and a slideshow (S).
- **Similar shots**: photos taken within about 2 minutes that look alike (Vision feature prints; a looser bar
  inside 15-second bursts) become a stack, shown in the library as one tile with an "N similar" badge. Each shot is
  scored (Apple's aesthetics score on macOS 15+, sharpness, face capture quality, eyes open, resolution); the best
  is ticked with reasons ("Sharpest · everyone's eyes open · 12 MP"). Tick more to keep them; the rest go to Review.
- **Free up space**: photos without family (at least one face and no family face; photos with no faces are never
  included; named people count as family, and any group can be marked or unmarked), screenshots and utility
  photos, and videos over 500 MB. Untick to keep; the rest go to Review.
- **Memories**: albums made from the library (nothing moves): "<child> growing up" with ages from the Family
  profile, trips (over 100 km from home), On this day, Best of each year, and your own albums. **Timeline video**:
  a 1080p MP4 in `~/Movies/Hearthbox` with slow pans and zooms, optional clips, age/date captions and your music
  (trimmed and faded), 1, 3 or 5 minutes, made in the background with progress and Cancel.
- **Places**: a map with clustered pins and a list of places by count; click either to see the photos. Place
  names are **off by default**: when you turn them on, rounded locations (about 10 km) are sent to Apple Maps to get
  a name, slowly and once per area, and kept in the index. Photos themselves never leave the Mac.
- **Duplicates**: finds exact copies of photos, videos and documents (same fingerprint) and the same photo saved
  at a different quality (perceptual hash). Photos → Duplicates lists photos and videos; Documents → Duplicates
  lists documents and any other files. Keeps the best copy; extras go to **Review**, never deleted. A look-alike
  group is built around the copy it keeps: every other copy is within a few bits of that photo, so similar (but
  different) shots are never chained together. The RAW and JPEG of one shot, and the two halves of a Live Photo,
  are never called duplicates of each other.
- **Documents**: **All documents** lists every document by topic folder, filtered by name or the text inside.
  **To sort**: the AI reads PDFs, Word, RTF and text files and suggests a topic folder (Tax, Medical, Work…) and
  clear names. Nothing moves until you approve. Corrections are remembered. **By person** shows each family
  profile with their documents (assigned to them, or mentioning their name or nicknames).
- **Ask your documents** (Documents → Ask, or type a question in Search): "When does my passport expire?",
  "How much is the health insurance premium?". Hearthbox finds the best passages in your own documents with the
  search index (BM25, narrowed by the people, topic and years the question names) and answers on the Mac: with
  Apple Intelligence when the Mac has it, otherwise with the date, amount or name next to the matched words plus
  the passages, matches highlighted. Source documents are clickable chips. ID numbers stay masked; nothing is
  sent anywhere.
- **Important dates**: expiry, renewal, due, valid-until and warranty dates are read from documents by the words
  next to them ("Date of expiry", "Renewal date", "Due date", "Valid upto", "2 year warranty" from the purchase
  date); issue and birth dates are left out. **Coming up** on Today and **Upcoming** on By person list them with
  the days left. Each can be added to Reminders (macOS asks the first time) or marked not important, and a
  notice comes 30 and 7 days before (Settings > General > Notifications).
- **Encrypted export** (By person → Export…): one person's documents in topic folders, with an `index.html`
  summary, in an AES-256 encrypted disk image (made with `hdiutil`). The password is asked twice and never
  stored; files are copied straight into the mounted encrypted image. **Share…** sends the image by AirDrop,
  Mail or Messages.
- **Scan paper with your iPhone** (Continuity Camera): **File > Import from iPhone or iPad > Scan Documents** or
  **Take Photo**, or the **Scan** button on To sort and Today. The PDF lands in `~/Hearthbox Inbox` (added as a
  Documents folder if no chosen folder holds it), is read like any document, and To sort suggests where it goes.
  Scans you drop on the window go through the usual drop preview.
- **Backup**: mirrors your folders to an external drive, copies only new or changed files, moves files on
  the drive when you moved them on the Mac, verifies every copy by fingerprint, and re-checks a slice of old
  copies on each run. Never deletes a current copy.
  - **Versions**: when a file changes, the copy it replaces goes to `.Hearthbox Versions/<date time>/` on the
    drive (same folders), instead of piling up as "name (2)". They are thinned to one a day for 7 days, one a
    week for 8 weeks and one a month for 12 months (Settings > Backup; or keep every version). Old "(2)" copies
    from earlier versions of Hearthbox move there once, only when they are clearly such copies.
  - **Restore** (Backup → Restore Files…): browse the backup by folder or search it by name, look at a file's
    earlier versions, and restore files or folders to where they were or to a folder you choose. A restore never
    replaces a file (a taken name gets " (2)"), each copy is checked, and History can undo it (the restored
    copies go to the Trash).
  - **Every file** (Settings > Backup, off by default): back up all files in your folders, not only photos,
    videos and documents. System, app, cache and hidden folders are still left out.
  - **A second backup place**: another drive, or a folder that iCloud Drive or Google Drive keeps in sync. Each
    place has its own status card.
- **Renames**: files with meaningless names (GUIDs, `IMG_1234`, `Scan 12`, `document(3)`, WhatsApp names…) get a
  suggested clear name, e.g. `2024-03 Chase Bank Statement.pdf`. Photos can optionally be renamed to their capture
  date (`2024-12-22 18.14.05.heic`, off by default).
- **Family** (Documents → By person): a profile for each family member (name, aliases, relationship, date of birth, employer or school,
  emails, phones, and ID and account numbers as labelled rows: **last 4 characters only**). A new person starts
  with the rows common where the Mac is set up (US: Social Security number, driver's license, passport, health
  insurance, bank account; UK, Canada, Australia and India their own; elsewhere national ID, tax ID, passport,
  driver's license, insurance policy, bank account); **+ Add ID** offers all of them or a label of your own.
  Documents are matched by those last 4 whatever the label, more strongly next to an ID word (SSN, SIN, TFN,
  NI, passport, account…). ID numbers found in documents (US SSN, UK National Insurance, Canada SIN, India PAN
  and Aadhaar, passports, IBAN, card numbers) are stored masked, last 4 only. Documents get a **Person**: a deterministic matcher looks for these details first; only when it is
  unsure does Apple Intelligence pick a person (it sees names, aliases and relationships, never IDs or contacts).
  The keyword engine uses the matcher only. Changing a profile re-checks documents in the background. You can
  set the person by hand; that choice is kept.
- **Document folders** (Documents → Folder layout): `Topic`, `Person/Topic` or `Topic/Person`. Documents with no
  person go to `Shared`. Approved documents can also get their topic and person as Finder tags.
- **People** (macOS 27+): finds faces in photos in the background with Apple's MediaIntelligence face grouping.
  Name a group, link it to a family member, merge groups, remove a wrong face. Names are stored per face, so they
  survive re-grouping. Filter the library by person, see people in the viewer's info panel, and optionally tag
  photos in Finder. On older macOS the screen explains why it is unavailable.
- **Downloads & Desktop clean-up**: installers (`.dmg`, `.pkg`, `.zip`…) older than 30 days, screenshots, and files
  not opened or changed for over a year. Move them to the Review folder or sort them into the library.
- **Disk Space**: space by kind, largest files and folders, and how much duplicates and clean-up could free.
- **Organize Photos** sorts photos **and videos** by date (or event). The plan preview lists the folders the files
  come from: untick a folder, or single files, before you confirm.
- **Plan preview**: every move, rename or tag shows a summary first (e.g. "Move 214 photos from Downloads to
  Photos/2024 · Rename 12 files · Tag 40 files with Emily") and nothing changes until you confirm.
- **Files that belong together move together**: a Live Photo (`IMG_1.HEIC` + `IMG_1.MOV`), a RAW+JPEG pair
  (`DSC_1.NEF` + `DSC_1.JPG`) and sidecars (`.aae` edits, `.xmp`) always go to the same folder with the same new name,
  only the extension differs. If the photo stays, its companions stay too.

## Safety

- **Undo**: Edit > **Undo Last Move** (⌥⌘Z) puts back the last batch of moves, renames and Finder tags, even after
  a relaunch. ⌘Z and ⇧⌘Z are left to text fields, so undoing your typing never moves files.
- **History** (Safety & Setup > History): every batch Hearthbox ever made, with its date, what it was ("Organized
  photos and videos", "Moved 12 extra copies to Review") and how many files, each with its own Undo.
- **Review** (Safety & Setup > Review): files are parked, never deleted. They live in a `Hearthbox Review` folder
  (in the library folder, or in your first photos / whole-Mac / documents folder), one subfolder per reason
  (Duplicates, Similar shots, Cleanup…). The Review screen lists them by reason: **Restore** puts them back where they
  were (and can itself be undone); **Move to Trash** asks first, and Finder's Put Back still works. An option
  (off by default) moves items parked for over 30 days to the Trash when Hearthbox opens. Files parked by older
  versions in `Review (duplicates)` show up here too; that folder is left as it is.
- **Crash-safe moves**: each move is written to the journal before the file moves and marked done once the index
  follows. If the Mac crashes in between, the next launch finishes the move (so Undo still works) or forgets one
  that never happened.
- **iCloud-only files** ("Optimize Mac Storage"): a file whose content is only in iCloud is never opened, so
  Hearthbox never downloads your iCloud Drive. It is indexed from its name, size and dates, shown with a cloud
  badge, and left out of duplicates, backup, thumbnails, faces and text reading, with a count on those screens.
  Once you download it, the next scan reads it like any other file.

## Scan my whole Mac

"Scan my whole Mac" (setup screen, or **Add folder** in the sidebar) adds your home folder and, if you agree to each,
every external drive as **Photos & documents** folders. The scanner skips:

- hidden files and folders, app bundles and other packages (`.app`, `.photoslibrary`…). Pages, Keynote, Numbers
  and `.rtfd` documents saved as packages are indexed as one document.
- `~/Library`, `Applications`, `System` and other system folders at the top of the home folder or a drive
- `.Trash`, caches (`Caches`, `cache`, `.cache`), `DerivedData`, `node_modules`, `.git`, Time Machine and iPhone backups
- the Review folders, the backup copy, and chosen folders nested inside another (scanned on their own)
- images under 20 KB (icons and thumbnails)

Only photos, videos and documents are indexed.

## Choosing folders, and what is left out

Setup and Settings > General show a folder tree: this Mac's home folder, iCloud Drive and each
drive. Tick a folder to include everything in it, including folders made later; untick a folder
inside to leave it out (the parent then shows a dash). A new library starts with Pictures,
Documents, Desktop and iCloud Drive ticked. Each row shows its size and how many photos, videos and
documents it holds, worked out from file names and sizes only. Desktop, Documents, Downloads,
iCloud Drive and drives are only read once you tick them, because macOS asks first.

Some folders are kept whole rather than looked through:

- **Code projects**: a folder with a `.sln`, `.csproj`, `package.json`, `Package.swift`,
  `.xcodeproj`, `pom.xml`, `build.gradle`, `Cargo.toml`, `go.mod`, `pyproject.toml`, `setup.py`,
  `CMakeLists.txt`, `Gemfile`, `composer.json` or a `.git` folder. Nothing inside is indexed,
  organized or shown. Turn on "I write software: back up my code projects" to back them up
  (build output such as `bin`, `obj`, `build`, `dist`, `target` and `node_modules` is skipped).
- **App libraries**: Photos, Music, Lightroom, iMovie, Final Cut Pro, Logic and GarageBand libraries.
- **Virtual machines**: Parallels, VMware, UTM and VirtualBox.
- Time Machine and Hearthbox's own backup folders.

They are listed under the tree with their sizes. A folder you tick yourself is always scanned.
Upgrading to 0.5 takes files an older version indexed inside such folders out of the index; the
files themselves are not touched.

## Protection: how many copies each file has

Safety & Setup > Protection answers one question: does every file have a second copy on another
drive? Hearthbox recognises drives by their volume UUID and their physical disk (two partitions of
one disk are one drive; the Mac's own disk is one drive; a folder kept by iCloud Drive or another
cloud service counts as that service). For each photo, video and document it counts the separate
drives that hold the same content: the library folder, a duplicate elsewhere in your folders, and
verified backup copies. The screen shows a headline ("All 7,266 files have two copies" or "312
family photos have only one copy"), a bar per kind, free space per drive, drives that are not
plugged in (with when they were last seen), and the folders whose files still have one copy.
Today shows the same headline. Backup details and settings are one click away.

Where each library and backup folder sits on its drive is stored as drive id plus path on the
drive, so a copy still counts while its drive is unplugged or mounted under another name. Each Mac
gets a stable id (`mac-id` in Application Support) for working with several Macs later.

To run the disk-image tests (they make, mount and eject two 200 MB images):
`HEARTHBOX_DISK_TESTS=1 swift test --filter DrivesTests`.

## Backup pool

The pool is a set of drives that together keep a second copy of every file. Your library is copy
one; Hearthbox puts copy two on a pool drive on a different physical disk. Family photos (photos with
a named person), home videos and documents tied to a family member get a third copy when there is
spare room. Files in Downloads and feature-length videos get one copy unless you ask for two.

- **Placement.** A folder (an event, a month, one person's documents) goes to one drive when it
  fits; a folder already started on a drive continues there. Only folders that fit nowhere are split.
- **Plain files.** Each drive holds `Hearthbox Pool/<this Mac>/<folder>/...` with `manifest.json`
  and `index.html` listing every file, so any Mac can open them without Hearthbox.
- **Checked.** Every copy is verified by SHA-256 when made, and re-read about once a month in daily
  slices. A damaged copy is replaced from the library or another good copy.
- **Unplugged drives.** The pool works with the drives it has; files for a missing drive wait,
  Protection turns amber and a notification asks you to plug it in. Plugging a pool drive in
  catches up straight away.
- **Full drives.** Drives are filled to 90%. Above 85%, whole folders move to emptier drives: copy,
  verify, then remove from the full drive. A copy is never removed unless the file still has its
  copies elsewhere. When every drive is full, Protection shows how many GB are missing.
- **Failing or lost drives.** SMART warnings, repeated damaged copies, or 30 days unseen mark a
  drive. Replace rebuilds its contents on a new drive from the other copies; Remove copies what is on
  it elsewhere first and then lets it go (its files stay on the drive).
- **Deleted files** stay in the pool for 30 days before their space is reused. Renamed or moved
  files are renamed on the drive, not copied again.
- The backup folders from before the pool became pool drives, keeping their copies.
- The pool runs as a background job (Pause stops it); Back Up Now runs it to the end.

## Guided setup

Hearthbox works in stages, so nothing heavy is done for files that turn out to be extra copies. A
guided setup takes you through them once (and picks up where you left off after a relaunch; Later
puts it off, and a banner brings it back):

1. **Choose** the folders and drives to look through, and where the library's Photos, Videos and
   Documents folders go (each can be on a different drive).
2. **Find**: every file is listed with its size and dates. A table shows, per folder, how many
   photos, videos and documents it has and how big they are.
3. **Fingerprint**: a SHA-256 for every file (and a look-alike fingerprint for photos), with the
   time left. Files only in iCloud are matched by name and size, never downloaded.
4. **Duplicates**, grouped by the two folders they are in, with a suggested keeper: one already in
   the library, in a named folder rather than DCIM or Untitled, the original rather than an edit
   or copy, on this Mac rather than an old drive, then the oldest. Accept all suggestions at once
   or pair by pair. Extras on the same drive go to Review on that drive (kept 30 days); extras on
   another drive stay where they are and count as a backup copy. Nothing is deleted.
5. **Organize**: one copy of each file goes into the library. Folders with a name of their own
   ("Goa trip", "Taxes 2023") stay whole, as albums; only loose photos and camera folders (DCIM,
   Untitled, date folders) are sorted by date. Files already on the library's drive are moved
   (History can undo it); files on other drives are copied and their originals stay.
6. **Back up**: Backup 1 and Backup 2, on two different drives, neither of them the library's.
   Each has a Photos, a Videos and a Documents folder (by default in a "Hearthbox Backup" folder on
   the drive; each can be changed). Choosing a drive shows what it needs and its free space, with
   Start. Backups copy the library only, each file once, checked by fingerprint; copies an older
   backup left on the same drive are moved into place instead of copied again. Old copies of a
   file can be cleared (to Review) once the library and both backups have it: three copies.
   Settings from before 1.4 (the backup drive, the second backup place, pool drives) become
   Backup 1 and 2, and the pool stops.
7. **Make searchable**: thumbnails, faces, photo content, quality, document text and AI sorting,
   once for each file: on the library's copy, or on one copy of a file not in the library yet;
   other copies are skipped. Until step 7, only listing and fingerprints run in the background.

After setup, the folders are watched and new files go through the same stages on their own;
Home shows one line about the week (new files, organized, extra copies to Review, backed up).

The sidebar has four places: **Home** (overview, Backup, One library, Protection, iCloud space,
Review, History), **Photos** (All, People, Places, Memories, Similar, Duplicates), **Documents**
(All, To sort, By person, Duplicates, Ask) and **Clean up** (Free up space, Downloads and Desktop,
Disk space, Keep it tidy). Each place's screens are chips along the top. Folders are added from
Home. Settings has three tabs: General, Backup, and Privacy and AI.

**Home** shows the totals, what is running now, and one row per folder with how far each stage
has got: found, fingerprinted, extra copies, in the library and backed up, with the library and
its backups below.

A folder added later (from the sidebar or the folder tree) is scanned straight away.

## One library

Safety & Setup > One library gathers one best copy of everything into one library. The library has
three folders, each chosen on its own (Settings > General, setup, and the top of One library), each
shown with its drive, free space and an **iCloud** badge when it syncs to iCloud:

- **Documents** (default `~/Documents`, which syncs through iCloud when Desktop & Documents is on),
  by person and topic.
- **Photos** (default a `Hearthbox Photos` folder on the largest connected drive that is not iCloud
  and not a backup-pool drive, else `~/Pictures/Hearthbox Photos`), by year or event.
- **Videos** (default `Hearthbox Videos` the same way, else `~/Movies/Hearthbox Videos`). A Live
  Photo's movie always stays with its photo in Photos.

Settings from before 1.1 had one library folder: its `Documents` and `Photos` folders become the
bases and videos stay in `Photos` where they were filed, so nothing moves. Changing a folder later
asks whether to move the library's files there (plan preview, one History batch, undoable) or leave
them and use the new folder for new files only. Organize, To sort, dropped files, Automations, Copy
to the library and Archive from iCloud (photos to Photos, videos to Videos) all file by kind.

Before copying or moving into the library, the preview says how many files and GB go to each folder,
how much of it uploads to iCloud, and blocks with the GB short when a drive lacks the room. More than
5 GB (Settings > Backup) going into iCloud is shown in amber, with the advice that photos and videos
are better kept outside iCloud; your iCloud plan's remaining space cannot be read, so Hearthbox says
it "may fill up" rather than a number.

The backup pool covers all three folders. A library folder in iCloud with Optimize Mac Storage has
files that are only in iCloud: for files inside the library, Hearthbox downloads them a few at a time
(keeping 10 GB free) so the pool can copy them; photos and videos over 100 MB wait until you allow it
in Settings > Backup. Files elsewhere in iCloud are still never downloaded. iCloud Drive (including
a synced Documents folder) counts as its own drive on Protection: a document in iCloud plus one pool
copy is two copies.

- **Measure.** For this Mac, iCloud Drive and each drive: files, size, what exists only there and
  what is also elsewhere; whether the library's disk and the backup pool have room, and how many GB
  are missing.
- **Organize in place, copy only what is missing.** For each piece of content not in the library,
  one copy goes in: photos and videos by year or event, documents by person and topic, edit
  sidecars and Live Photo videos with their photo. If the content is already on the drive the
  library folder is on, that file is moved into place (a rename: no extra space, even on a full
  drive, as long as a few MB are free for the folders). Otherwise the best copy (full resolution,
  real date, original format, not a messaging-app copy) is copied in and checked by SHA-256, while
  there is room; what doesn't fit stays where it is. The preview shows what moves (0 GB) and what
  is copied. History can undo the batch: moved files go back, copies go to the Trash.
- **Files already on backup drives.** A file on a pool drive's old folders with the same content
  (SHA-256) as a library file counts as that file's backup copy, so the pool doesn't copy it
  again. Its folder is never offered as Safe to clear.
- **Drive by drive.** Plug in one old drive at a time: add what the library is missing, let the
  pool make the second copy, then clear it.
- **Safe to clear.** A folder appears when every file in it is in the library and has a checked
  copy on a pool drive. Moving it to Review frees the space; Review keeps it 30 days. Nothing is
  cleared automatically.
- **Two Macs.** The home Mac (a Mac mini or iMac) keeps the library and shares an Inbox folder with
  File Sharing (Hearthbox only opens the settings pane). A companion MacBook picks that shared Inbox
  and copies its new photos, videos and documents there about hourly, each checked and remembered as
  sent home; they stay on the MacBook too. Each Mac writes a small heartbeat file into the Inbox and
  iCloud Drive/Hearthbox; while another Mac's heartbeat is under 10 minutes old, automatic rules only
  suggest.

## iCloud space

Safety & Setup > iCloud space frees iCloud storage without losing anything.

- **What can go**, each with a count and size: large old videos (over 200 MB and a year old by
  default), bursts and similar shots (the sharpest one with eyes open stays), screenshots and screen
  recordings older than 90 days, exact duplicates and lower-resolution copies (the best copy stays),
  forwarded or saved images, photos of other people (no family member found), photos of receipts,
  bills and IDs, and iCloud Drive files already in the library with two copies. The first four are
  ticked; forwarded images and photos of other people are for looking through first. Favorites are
  left out except for large videos.
- **Archive first.** Originals (with Live Photo videos and edits) are downloaded from iCloud as
  needed and saved to `<library>/Archive from iCloud/<year>/` with a JSON file holding the date,
  place, favorite, albums and original name. Hearthbox shows the size first and stops when the
  library's disk lacks room. Receipts can also be filed into Documents/Receipts as PDF.
- **Remove only with two copies.** An item can leave Photos only when every archived file is in the
  library unchanged and has a checked copy on a pool drive. By default Hearthbox only adds such
  items to the album "Hearthbox: archived" and you delete them in Photos; with that setting off,
  Photos shows its own confirmation. Deleted items stay in Recently Deleted for 30 days before
  iCloud frees the space. iCloud Drive files go to the Trash, and History can undo it.
- **Lighter copies** (off by default): a 1080p HEVC copy of a family video replaces it in Photos
  with the same date, place and favorite; it loses album membership and edits.
- Analysis uses the photos' local thumbnails on this Mac; nothing is sent anywhere. iPhone backups
  and Messages attachments are not visible to apps: the screen links to iCloud settings for them.
- Once a month Hearthbox suggests it when a gigabyte or more could go; Today shows a card.

## Multiple Macs

Two or more Macs signed in to the same Apple Account can share one family library
(Safety & Setup > One library > Share with my other Macs).

- **What is shared**: family profiles, Automations rules, the topic list, History entries, pool
  drives, protection status and a heartbeat. File indexes and files are never shared; each Mac
  keeps its own index.
- **How**: each Mac appends entries to its own log in `iCloud Drive/Hearthbox/<mac-id>/`, sealed
  with ChaCha20-Poly1305. The key comes from a family passphrase (PBKDF2-SHA256, then HKDF) and is
  kept in the Keychain; the passphrase itself is not stored. A wrong passphrase is refused and reads
  nothing. Changing the passphrase re-encrypts this Mac's entries; the other Macs ask for the new
  one. When two Macs change the same thing, the newer change wins on both (hybrid logical clock).
- **Folder owners**: each folder and drive is looked after by one Mac. The home Mac looks after the
  library, the pool drives, iCloud Drive and synced Desktop & Documents; a companion its own
  folders. Only the owner moves, renames or backs up there; other Macs can view, search and
  approve, and what they approve is sent to the owner as a request (both Macs show its status).
  Automatic rules act only in folders this Mac looks after.
- **Take over**: when a Mac is retired, another one takes over its folders after you confirm.
- **Companion's Today**: "Last checked on Mac mini 3 hours ago: all files have two copies", or how
  many files are on the MacBook only, not sent home yet.
- **Pool drives on the wrong Mac**: each pool drive remembers its Mac. Plugged into another Mac,
  Hearthbox does not write to it unless you add it there too.

## Two-phase scanning

1. **Quick scan** (minutes): lists every file with its size, date and photo details (EXIF date, size, GPS). The
   library is usable straight away.
2. **Background queue**: fingerprints (SHA-256, plus a perceptual hash for photos), then the AI reads documents.
   It runs at low priority in small batches, waits while Low Power Mode is on, and can be paused from the
   sidebar or toolbar. Progress lives in the database, so it resumes after a restart. Changed files go back into
   the queue. On macOS 27 it also finds faces in photos. Duplicates and backup only use files that have a fingerprint and say how many are still waiting.
   The Documents screen fills in as results arrive.

## Background work: what runs when

After the quick scan, background work runs at low priority in small batches. It waits while Low Power Mode is on
and stops when you press Pause. Settings > Background Work (also the menu next to Pause) controls it:

- **Priority**
  - **Balanced** (default): jobs take turns in this order: fingerprints, search entries, thumbnails, AI reading of
    documents, faces, photo quality, video lengths, document text and OCR, important dates, what is in photos, place
    names. Fingerprints no longer have to finish for every file first, so documents are read while videos are
    still being fingerprinted. Duplicates and backup still use only fingerprinted files.
  - **Documents first**: document fingerprints and document jobs run first, in bigger batches. Photo jobs run when
    documents have nothing left, and every 4th round so they never stall.
  - **Photos first**: the same, the other way round.
- **Switches**: turn off fingerprints, thumbnails, AI document sorting, document text and OCR, important dates,
  faces, photo quality and similar shots, or what is in photos. A job that is off shows as "Off" in the status,
  not as waiting. Search entries are always on; place names keep their own setting under Privacy.
- **Speed**
  - **Gentle** (default): one job at a time.
  - **Faster**: a documents lane and a photos lane run side by side, only while the Mac is plugged in. On battery,
    in Low Power Mode or when the Mac is hot it drops back to one lane by itself. Each job belongs to one lane, so
    no file is worked on twice, and database writes go one at a time.

Today and the status bar show what is running now, per lane.

## AI

Document topics come from a `TopicClassifier`:

| Engine | When |
| --- | --- |
| `AppleIntelligenceClassifier` | macOS 26+ on Apple silicon with Apple Intelligence on. Private, free, offline. |
| `KeywordClassifier` | Every other Mac, and as a fallback if the model fails. |

Both suggest a topic and, for meaningless file names, a new name. The keyword engine builds names as
`<yyyy-MM-dd> <Topic> <first words of the document>`. Results are stored in the index (`doc_analysis` table).

To add a downloadable open-source model (for example with MLX), implement `TopicClassifier` and return it
from `Classifiers.best`.

## Search

Search (sidebar, toolbar or ⌘F) finds photos and documents by what is in them, all on this Mac:

- **Photos:** things and scenes from Vision (beach, dog, birthday cake, with everyday synonyms such as
  puppy → dog), words in the photo (OCR), named people from face groups, place names and dates.
- **Documents:** the full text of every page (PDF, Word, RTF, text, Pages/Numbers/Keynote, Excel and
  PowerPoint), scanned pages read with OCR, names, organisations, places, dates, amounts, emails, phone
  numbers and ID numbers (stored masked, last 4 only), linked to Family profiles.
- **Filters:** type `person:Emily`, `place:Hawaii`, `kind:photos`, `topic:Finance`, `2023`, `2019-2021`,
  `from:2024-03 to:2024-05`, or pick them from the menus; they show as chips.
- **Ask in plain English:** a sentence ("photos of Emily with the dog in Hawaii last summer") is turned into
  chips by Apple Intelligence when the Mac has it, otherwise by simple rules. Press Return or click Ask.
- **Spotlight:** results also appear in Spotlight and open in Hearthbox (Search settings → Show in Spotlight).
- **Leave folders out** (Search settings): their files' text and contents are never read.

Text is read in the background queue at low priority (SQLite FTS5 index, schema version 5).
Photo search by free description (MobileCLIP) is not included: Apple's MobileCLIP weights are licensed
for research only.

## Build and run

Requires macOS 14+ and Xcode 16+ (Xcode 26 for Apple Intelligence). Build with Xcode's toolchain: if
`xcode-select -p` shows `/Library/Developer/CommandLineTools`, either run
`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` once or prefix commands with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```sh
swift test             # core engine tests
swift run Hearthbox    # run the app
scripts/make-app.sh    # dist/Hearthbox.app + Hearthbox-<version>.zip + .dmg (VERSION=1.5.0 to override)
```

Releases: pushing a tag `v*` runs `.github/workflows/release.yml`, which tests, builds and attaches the zip and DMG
to a GitHub Release. `ci.yml` builds and tests every pull request and push to main. If the build machine's SDK
lacks Apple Intelligence or face grouping, the build compiles them out (`NO_APPLE_INTELLIGENCE=1`).

Or open `Package.swift` in Xcode and press Run.

To install, copy `dist/Hearthbox.app` to `/Applications`. `ORGANIZER_DATA_DIR` still works as another name for
`HEARTHBOX_DATA_DIR`.

## Layout

- `Sources/OrganizerCore`: index (SQLite), scanner, fingerprints, duplicate finder, events, documents AI,
  backup engine, file mover with undo. No UI; fully unit tested.
- `Sources/Organizer`: SwiftUI app (setup, library, viewer, people, family, duplicates, documents, clean-up,
  disk space, protection and the backup pool, one library, iCloud space, multiple Macs).

App data lives in `~/Library/Application Support/Hearthbox/` (`index.sqlite`, `config.json`). The app used to be
called Organizer: on first launch its old `Application Support/Organizer` folder is moved to the new name, so
nothing is lost. The index upgrades
itself from earlier versions on first launch (schema version 3 adds family profiles, people in documents, faces
and tag history; version 4 adds favorites, video lengths, photo scores, similar-shot stacks, family marks,
albums and place names; 9–13 add scan units, drives, the backup pool, "sent home" and iCloud archive records).
Face-grouping data lives in `Faces/` in the same folder. With sharing on, `shared-published.json` and
`shared-extra.json` there remember what this Mac shared.

Thumbnails are cached on disk in `Thumbnails/` (two sizes, 320 and 1024 px, keyed by path, size and change date),
made in the background newest first, trimmed to 2 GB (least recently seen first) and cleaned when files leave the
index; a memory cache sits in front. Delete the folder at any time; it is rebuilt.

Scroll benchmark: `open -n --env ORGANIZER_PERF=/tmp/perf.json --env
HEARTHBOX_DATA_DIR=<test data> dist/Hearthbox.app` scrolls the grid twice (cold, then warm), writes frame times
and memory to the file and quits. On 20,000 photos (3000×2250 JPEGs) both passes ran at 120 fps with p99 frames of
8.3 ms, 0–2 hitches per pass, under 1% blank cells and 420–460 MB of memory; the grid cache for 20,000 photos is
about 340 MB.

To try the app without touching that data (for example on test folders), give it another data folder:

```sh
HEARTHBOX_DATA_DIR=~/HearthboxTest swift run Hearthbox
open -n --env HEARTHBOX_DATA_DIR=$HOME/HearthboxTest dist/Hearthbox.app
```

Unit tests never use the data folder: they work on in-memory or temporary databases.

## Privacy

- Everything runs on the Mac; the only network calls are the optional place-name lookup (off by default) and the
  once-a-day update check (GitHub, nothing about you is sent; Settings > General).
- **Ask** answers on the Mac (Apple Intelligence runs on-device); the export password is never saved; Reminders
  are only added when you choose Add to Reminders.
- The Apple Photos library is only read, and only when you turn it on. Thumbnails come from what Photos keeps on
  the Mac; nothing is downloaded from iCloud, except originals you choose to archive (iCloud space). Hearthbox
  changes Photos only when you click: an album "Hearthbox: archived", and deleting behind Photos' own
  confirmation.
- Sharing with your other Macs is off until you turn it on; what is shared is encrypted with your family
  passphrase before it reaches iCloud Drive.
- Documents about tax, health or identity, and any with an ID number in them (Social Security, national ID,
  passport, account numbers), are kept **out of Spotlight** by default, where their text would show to anyone at the Mac. They stay
  searchable inside Hearthbox. Settings > Privacy can include them.
- The data folder (`~/Library/Application Support/Hearthbox`) is readable only by your user account (folder 0700,
  index and settings 0600).
- Later, with the App Store build: the App Sandbox (it moves the data into a container, so it waits for that
  release) and an encrypted index (SQLCipher).

## App Store notes (later)

The app stores security-scoped bookmarks for every folder the user picks, so it works inside the App
Sandbox. Publishing needs an Xcode app target with the sandbox entitlements
`com.apple.security.files.user-selected.read-write` and `com.apple.security.files.bookmarks.app-scope`.

## License

MIT. See [LICENSE](LICENSE).
