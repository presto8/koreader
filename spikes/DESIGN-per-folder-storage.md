# Design: replacing "All files access" with per-folder grants (KOReader, Android)

Draft. Decisions marked **[spike]** wait on the results of `spikes/001-saf-native-open`.

**Status:** spike 001 ran on a Pixel 7 with Android 17 and the result is **tier C**. Path access and the `/proc/self/fd/N` reopen are both denied; raw fd I/O works. Plan: a native path→fd shim instead of per-engine patches (see the spike 001 verdict).

## Today

| Where | What |
|---|---|
| `platform/android/luajit-launcher/app/src/main/AndroidManifest.xml` | `MANAGE_EXTERNAL_STORAGE` (API 30+), `READ/WRITE_EXTERNAL_STORAGE` (maxSdk 29), `requestLegacyExternalStorage`, targetSdk 30 |
| `MainActivity.kt` `hasMandatoryPermissions()` / `requestMandatoryPermissions()` | Blocks start-up until "All files access" is granted (`ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION`) |
| `datastorage.lua` | Settings, plugins, fonts, dictionaries and patches live in `/sdcard/koreader` |
| `frontend/device/android/device.lua` | `home_dir = getExternalStoragePath()`; `isValidPath` restricts browsing to `/sdcard` |
| Everything else | POSIX paths: `lfs`, `io.open`, crengine/MuPDF/djvulibre/sqlite, `.sdr` sidecars next to books, `util.partialMD5(path)` |

KOReader already has one SAF use: FM **+ → Import** (`ACTION_OPEN_DOCUMENT`), which copies the picked file into the current folder.

## Goal (own fork)

No `MANAGE_EXTERNAL_STORAGE`. The user grants one or more **library folders** with the system folder picker. The grants persist across restarts, and KOReader reads and annotates books in those folders.

## Building blocks

1. **Data dir** → app-specific external storage `getExternalFilesDir(null)` (`/sdcard/Android/data/<pkg>/files/koreader`). It needs no permission, is still reachable over USB/MTP on most devices for patches, fonts and plugins, and is wiped on uninstall, so we need a one-time migration plus a backup/export entry. `datastorage.lua` then needs a single path change.
2. **Folder grants** → `ACTION_OPEN_DOCUMENT_TREE` + `takePersistableUriPermission`. Show a list of library folders in the FM, with Add and Remove. The OS limits apps to 128 or 512 grants, which is plenty.
3. **Book access**: three tiers, picked by the spike:
   - **A. Direct path works under the grant (T1/T3 pass)**: on some Android versions, FUSE honours the SAF grant for the same path. Then almost nothing changes beyond (1) and (2).
   - **B. `/proc/self/fd/N` reopen works (T5 pass)**: browse with `DocumentsContract` and open a book by asking Java for a fd. Hand the engines the `"/proc/self/fd/N"` path, unchanged. Keep the fd for the document's lifetime and key settings by a stable id (document URI hash, or `partialMD5`) instead of the path.
   - **C. Only raw fd ops work (T6 pass, T5 fail)**: add fd-based open entry points in koreader-base. Possible routes, all unverified: MuPDF via a custom `fz_stream` (koreader-base already opens from memory and streams in `wrap-mupdf.h`), crengine via an `LVStream` over the fd, and djvulibre via its stream-feeding API (`ddjvu_stream_write`). sqlite isn't involved here, since it only opens files under our data dir.
   - **D. Nothing works**: fall back to copying the book into a cache, which is the import/mirror model.
4. **File browser**: on tier A, `lfs.dir` keeps working. On B or C, add a "virtual FS" layer for paths under a grant (`saf://<tree-id>/rel/path`). It backs `lfs.dir`, `lfs.attributes` and exists/size/mtime with a JNI `listChildren(treeUri, docId)` that returns name, mime, size and mtime in one call. Cache per directory. T2 measures the cost.
5. **Sidecars (.sdr)**: default to **hash/dir mode in the data dir** (`document_metadata_folder = "hash"` or `"dir"` already exists in Settings → Document → Book metadata location). This avoids writing into the user's folders entirely. Optionally, writing next to the book via SAF would need tmp+rename through `DocumentsContract` (T8).
6. **Features that assume free paths** (to audit): open-with/intent viewing (fine; already fd/URI), the "Go to folder" path dialog and folder shortcuts, file ops (copy, move, delete, rename via `DocumentsContract`), cover and thumbnail scans (coverbrowser, metadata extraction: fd per file), Wallabag/OPDS/cloud download targets (must be in a grant or the data dir), screenshots and export locations, the dictionaries/fonts/tessdata folders (move under the data dir), and calibre wireless (download dir = a grant).

## Effort guess (Kotlin launcher + Lua; the fork only)

| Tier | Launcher (Kotlin) | Frontend (Lua) | base (C/C++) | Rough size |
|---|---|---|---|---|
| A | picker + grant list + data-dir move | library-folder UI, home_dir, isValidPath | — | days |
| B | + listChildren/openFd JNI, fd lifetime | + virtual FS shim for lfs/io under grants, settings keyed by id | — | 2–4 weeks |
| C | same as B | same as B | fd entry points for 3 engines + archive/cbz | 4–8 weeks |
| D | copy-to-cache | cache management | — | ~1 week, poor UX |

## Next step

Spike 002: in `libkoreader-monolibtic.so`, wrap `open`/`fopen`/`stat` (linker `--wrap` or an interposer) so a virtual path like `/saf/<fd>/<name>` maps to `dup(fd)` + `lseek(0)`. Prove it by opening one SAF-picked EPUB and one PDF in PKOReader with no storage permission.
