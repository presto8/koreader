# Spike 002: native path→fd shim. Can KOReader open SAF-picked books with no storage permission?

**Verdict: YES.** Tested on a Pixel 7 running Android 17 on 2026-12-18. Log: `results-20261218-1235.log` (gitignored).

## What was built
- `base/safshim.c` is linked into `libkoreader-monolibtic.so` with `-Wl,--wrap=` for open, open64, fopen,
  stat, lstat, stat64, lstat64, access, opendir, readdir and closedir.
  `ko_saf_register(fd, name)` returns `/saf/<fd>/<name>`. Opening that path gives a `dup()` of the fd, rewound
  to offset 0. `opendir("/saf/<fd>")` lists only that name, because crengine opens a book as
  `LVOpenDirectory(dir)` + `OpenStream(name)`.
- Launcher (`-PscopedStorage=true`):
  - The broad storage permissions are removed, and there's no all-files prompt.
  - The data dir is `getExternalFilesDir()`.
  - A new `safOpenDocument()` call (ACTION_OPEN_DOCUMENT) keeps the `ParcelFileDescriptor` open and passes `fd|name` to Lua.
- Frontend: the file manager's **+** menu has **Open document (system picker)**. On resume, the fd is registered and `ReaderUI:showReader` opens the book.

## Results
| Check | Result |
|---|---|
| APK requested permissions | No storage permissions. `requestLegacyExternalStorage=false` |
| `appops MANAGE_EXTERNAL_STORAGE` | "No operations": never requested |
| Startup | Goes straight to KOReader, with no prompt |
| EPUB (crengine): *The Things They Carried*, picked from Recent | Opened (load 0.02 s, render 0.07 s), cover shown, paged 1 → 4 of 209 |
| PDF (MuPDF): `test/sample.pdf`, picked from Downloads | Opened, page 1 of 45 rendered |
| `--wrap` linking | 7/53/15 call sites reach `__wrap_open`/`__wrap_fopen`/`__wrap_stat`. The one remaining `open@plt`/`fopen@plt` call is the `__real_` fallback |
| `shimtest` (NDK binary run with `adb shell`) | Pass: stat, open, read, fopen, access, unknown path → ENOENT, directory view, and real `opendir` unaffected |

## Bugs found on the way
- `a and f()` truncates a multi-value return to one value. That lost the display name, so crengine saw `/saf/N/document` and refused it ("unsupported or invalid document").
- Calling `doShowReader` from the resume handler, outside a coroutine, crashes with "attempt to yield across C-call boundary" when a document fails to open. Use `showReader`.
- crengine opens the *directory* first, so the shim needs opendir/readdir/closedir wrappers, not just open.

## Not done yet
- Browsing granted folders (OPEN_DOCUMENT_TREE + DocumentsContract listing). Only single documents can be picked today.
- Stable identity across restarts: `/saf/<fd>/` changes on every launch, so history and sidecars keyed by path won't match next time. Key them by URI hash or partialMD5, and re-open persisted URIs on start.
- Writes (PDF annotations into the file, sidecars next to the book). Writes are refused today; metadata goes to the data dir.
- Two readers on the same fd share one file offset (the shim rewinds on open). That's fine for one open book at a time.
