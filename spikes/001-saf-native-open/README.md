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

## Verdict

_Pending device run._
