# Spike 001: can KOReader's path-based native code use per-folder (SAF) grants?

**Status: built and not yet run.** It needs an Android 11+ device.

## Why this is the spike that decides everything

On Android 11+, the recommended replacement for `MANAGE_EXTERNAL_STORAGE` is the Storage Access
Framework (`ACTION_OPEN_DOCUMENT_TREE` with a persisted grant). SAF hands out `content://` URIs and
file descriptors, not paths. KOReader opens everything by POSIX path: LuaJIT `lfs`/`io.open`,
crengine, MuPDF, djvulibre, sqlite. The design depends on which of these work once the app has
**no storage permission at all** and only a folder grant:

| # | Question (given: no storage permissions + one persisted tree grant) | Kills the idea if it fails? |
|---|---|---|
| T1 | Does a plain path `listdir()` of the granted folder work? (FUSE might honour SAF grants) | No. If it passes, the job shrinks a lot. |
| T2 | How fast is a `DocumentsContract` recursive listing, in ms per entry? | No, but it sets the file-browser design |
| T3 | Does `open()` on a file's direct path work? | No. Same as T1 |
| T5 | Does `open("/proc/self/fd/N")` on a provider fd work? (lets unmodified native code open the book) | **Yes**, unless T6 holds and we patch the engines to take fds |
| T5c | Does opening the `readlink` target work? | No |
| T6 | Do `dup`, `pread` at EOF, `lseek` and `mmap` work on the provider fd? (fallback: pass the fd itself into native code) | **Yes**, if T5 also fails |
| T7 | Cost of `openFileDescriptor` per file (thumbnails, metadata scans) | No |
| T8 | Write path: SAF create + write through `/proc/self/fd`, rename, then direct-path visibility (sidecars `.sdr`, highlights export) | No. Sidecars can move to the app data dir |

`android.system.Os.*` calls are thin JNI wrappers over the same libc syscalls the native engines
make. That is why a small Java app stands in for crengine/MuPDF here: no NDK or Gradle is needed.

## Files

- `AndroidManifest.xml`: declares **no** permissions; targetSdk 35 (so the real scoped-storage rules apply).
- `src/.../MainActivity.java`: buttons *Pick folder*, *Run tests*, *Forget grants*. Results are shown
  on screen and logged to logcat with tag `SAFSPIKE` (`PASS` / `FAIL` / `INFO`).
- `build.sh`: builds `build/saf-spike.apk` with aapt2, javac, d8 and apksigner. Output size: 17 KB.
- `run.sh`: `adb install`, launches the app, streams results and saves them to `results-*.log`.

## Toolchain (installed for this spike, no sudo)

- JDK 17 (Temurin): `~/.local/share/jdk/jdk-17.0.21.1+2`
- Android SDK (cmdline-tools, platform-tools, platform 35, build-tools 35.0.0): `~/.local/share/android-sdk`
- Env: `source ~/.local/share/android-sdk/env.sh`
- Remove: `rm -rf ~/.local/share/jdk ~/.local/share/android-sdk`

## How to run

1. On the device, enable USB debugging, plug it into the Mac, and accept the RSA prompt.
2. Put a few books (epub, pdf, djvu) in a folder, for example `Books/`, and avoid `Download/`. `Download/` and
   the storage root can't be picked as SAF trees on Android 11+.
3. `./run.sh`, then on the device tap **Pick folder**, choose `Books`, and tap **Use this folder** and then **Allow**.
4. The results stream to the terminal. Optional: a second run with an SD-card folder, and a run after
   a reboot (persisted grants should survive; tap *Run tests*).

## Verdict: PARTIAL, workable with an fd shim (tier C, made cheap)

Run on a **Google Pixel 7, Android 17 (API 37)**, targetSdk 34, no storage permissions, 2 persisted
tree grants (`Ebooks/`, `Recordings/`). Log: `results-20261218-085420.log` (not committed).

| Test | Result | Meaning |
|---|---|---|
| T1 path listdir | `Ebooks/`: **0 entries**. `Recordings/`: 5 entries (a media dir, so FUSE shows names) | FUSE does **not** honour SAF grants for paths. Tier A is dead. |
| T2 SAF walk | **2–7 ms/entry** | `DocumentsContract` listing is fine for a file browser (cache per dir) |
| T3 open(direct path) | **FAIL EACCES** (MediaProvider: "Permission to access file … is denied") | No path access to granted files |
| T5 open("/proc/self/fd/N") | **FAIL EACCES**. FUSE re-checks the real path on reopen | Unmodified engines **can't** be handed `/proc/self/fd/N`. Tier B is dead. |
| T5c open(readlink target) | **FAIL EACCES** | Same |
| T6 dup + pread(EOF) + lseek + mmap on the provider fd | **PASS** (497 KB EPUB fully mmapped) | **Everything works on the fd itself.** Tier C is viable |
| T7 openFileDescriptor | **11–16 ms per file** | OK for opening books; batch or skip for cover scans of large folders |
| T8 createDocument / pwrite on fd / renameDocument | **PASS** | Writing into granted folders works through SAF + fd |
| T8b reopen fd path O_RDWR, T8e/T8f direct-path write | **FAIL** EACCES/EPERM | Writes must use the fd too |

### What worked
- Raw fd I/O (`dup`, `pread`, `lseek`, `mmap`, `pwrite`) on descriptors from `ContentResolver.openFileDescriptor`, for reads and writes.
- SAF listing, create, rename and delete with persisted grants.

### What didn't
- Any path-based open of a granted file: direct path, `/proc/self/fd/N`, or the `/mnt/user/...` readlink target. On Android 17 this is the case even for files the app itself created through SAF.

### Surprises
- The `/proc/self/fd/N` trick that worked on Android 10 is fully closed: FUSE resolves the magic link and re-checks the caller against the real path.
- `Recordings/` (a media collection dir) lists by path, but its files still can't be opened.

### Recommendation for the real build
- Path → fd **shim in native code**, rather than patching each engine. KOReader on Android is a single
  `libkoreader-monolibtic.so`. Link it with `-Wl,--wrap=open,--wrap=open64,--wrap=fopen,--wrap=fopen64,--wrap=stat,...`
  (or add a small interposer) so that a virtual path such as `/saf/<n>/<file>` (or `/proc/self/fd/N`) returns
  `dup(N)` + `lseek(0)`, and `fstat` is used for stat. crengine, MuPDF, djvulibre, libarchive and Lua `io.open`
  then work unchanged. **This is the next spike (002).**
- Browse with `DocumentsContract` through a JNI `listChildren`, cached per directory.
- Sidecars go in the data dir (hash/dir metadata mode). Optional writes into the folder use `createDocument` + fd.
