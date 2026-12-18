package org.koreader.safspike;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.Intent;
import android.content.UriPermission;
import android.database.Cursor;
import android.graphics.Color;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructStat;
import android.util.Log;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.File;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.util.ArrayList;
import java.util.List;

/**
 * Feasibility spike: can KOReader's path-based native code work with folders granted through the
 * Storage Access Framework (ACTION_OPEN_DOCUMENT_TREE) and *no* storage permissions?
 *
 * android.system.Os.* are thin wrappers over the same libc syscalls (open, pread, mmap, ...) that
 * crengine / MuPDF / djvulibre / LuaJIT ffi use, so results here carry over to native code.
 *
 * Every result line goes to logcat with tag SAFSPIKE, prefixed PASS / FAIL / INFO.
 * adb: am start -n org.koreader.safspike/.MainActivity --ez autorun true
 */
public class MainActivity extends Activity {
    static final String TAG = "SAFSPIKE";
    static final int REQ_TREE = 1;
    static final String[] BOOK_EXT = {".epub", ".pdf", ".djvu", ".cbz", ".fb2", ".mobi", ".azw3", ".txt", ".zip"};

    TextView out;
    ScrollView sv;

    void log(String s) {
        Log.i(TAG, s);
        runOnUiThread(() -> {
            out.append(s + "\n");
            sv.post(() -> sv.fullScroll(View.FOCUS_DOWN));
        });
    }

    void pass(String s) { log("PASS " + s); }
    void fail(String s) { log("FAIL " + s); }
    void info(String s) { log("INFO " + s); }

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        // Stay clear of status/nav bars (edge-to-edge on newer Android) and force readable colours
        // (some e-ink/OEM themes draw light text on a white window).
        root.setFitsSystemWindows(true);
        int pad = (int) (16 * getResources().getDisplayMetrics().density);
        root.setPadding(pad, pad * 3, pad, pad);
        root.setBackgroundColor(Color.WHITE);
        LinearLayout bar = new LinearLayout(this);
        Button pick = new Button(this);
        pick.setText("Pick folder");
        pick.setOnClickListener(v -> pickTree());
        Button run = new Button(this);
        run.setText("Run tests");
        run.setOnClickListener(v -> runAsync());
        Button clr = new Button(this);
        clr.setText("Forget grants");
        clr.setOnClickListener(v -> forgetGrants());
        bar.addView(pick);
        bar.addView(run);
        bar.addView(clr);
        root.addView(bar);
        sv = new ScrollView(this);
        out = new TextView(this);
        out.setTypeface(Typeface.MONOSPACE);
        out.setTextSize(11);
        out.setTextColor(Color.BLACK);
        out.setText("KO SAF spike v0.2 - tap \"Pick folder\" and choose a folder with a few books.\n\n");
        out.setTextIsSelectable(true);
        sv.addView(out);
        root.addView(sv);
        setContentView(root);

        info("device " + Build.MANUFACTURER + " " + Build.MODEL + " Android " + Build.VERSION.RELEASE
                + " (API " + Build.VERSION.SDK_INT + "), targetSdk "
                + getApplicationInfo().targetSdkVersion);
        if (getIntent().getBooleanExtra("autorun", false)) runAsync();
    }

    void pickTree() {
        Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
        i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION | Intent.FLAG_GRANT_PREFIX_URI_PERMISSION);
        startActivityForResult(i, REQ_TREE);
    }

    void forgetGrants() {
        for (UriPermission p : getContentResolver().getPersistedUriPermissions()) {
            getContentResolver().releasePersistableUriPermission(p.getUri(),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            info("released " + p.getUri());
        }
    }

    @Override
    protected void onActivityResult(int req, int res, Intent data) {
        if (req != REQ_TREE || res != RESULT_OK || data == null || data.getData() == null) {
            fail("picker cancelled (res=" + res + ")");
            return;
        }
        Uri tree = data.getData();
        try {
            getContentResolver().takePersistableUriPermission(tree,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            pass("takePersistableUriPermission " + tree);
        } catch (SecurityException e) {
            fail("takePersistableUriPermission " + e);
        }
        runAsync();
    }

    void runAsync() {
        new Thread(() -> {
            try {
                runAll();
            } catch (Throwable t) {
                fail("crash " + Log.getStackTraceString(t));
            }
        }).start();
    }

    void runAll() {
        List<UriPermission> perms = getContentResolver().getPersistedUriPermissions();
        info("persisted grants: " + perms.size() + " (limit 128 on API 30+, 512 on some)");
        if (perms.isEmpty()) {
            fail("no persisted grant; tap Pick folder");
            return;
        }
        for (UriPermission p : perms) {
            info("=== tree " + p.getUri() + " read=" + p.isReadPermission() + " write=" + p.isWritePermission());
            testTree(p.getUri());
        }
        info("=== DONE");
    }

    static class Doc {
        String id, name, mime, rel;
        long size;
    }

    /** "primary:Books/x" -> /storage/emulated/0/Books/x ; "1234-ABCD:x" -> /storage/1234-ABCD/x */
    static String guessPath(String docId) {
        int c = docId.indexOf(':');
        if (c < 0) return null;
        String vol = docId.substring(0, c), rest = docId.substring(c + 1);
        String base = vol.equals("primary") ? "/storage/emulated/0" : "/storage/" + vol;
        return rest.isEmpty() ? base : base + "/" + rest;
    }

    void walk(ContentResolver cr, Uri tree, String docId, String rel, List<Doc> outList, int[] dirs, int depth) {
        Uri kids = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId);
        String[] proj = {DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_SIZE};
        try (Cursor c = cr.query(kids, proj, null, null, null)) {
            if (c == null) return;
            dirs[0]++;
            while (c.moveToNext()) {
                Doc d = new Doc();
                d.id = c.getString(0);
                d.name = c.getString(1);
                d.mime = c.getString(2);
                d.size = c.isNull(3) ? -1 : c.getLong(3);
                d.rel = rel.isEmpty() ? d.name : rel + "/" + d.name;
                if (DocumentsContract.Document.MIME_TYPE_DIR.equals(d.mime)) {
                    if (depth < 8) walk(cr, tree, d.id, d.rel, outList, dirs, depth + 1);
                } else {
                    outList.add(d);
                }
            }
        }
    }

    static boolean isBook(String name) {
        String n = name.toLowerCase();
        for (String e : BOOK_EXT) if (n.endsWith(e)) return true;
        return false;
    }

    static String hex(byte[] b, int n) {
        StringBuilder s = new StringBuilder();
        for (int i = 0; i < n; i++) s.append(String.format("%02x", b[i]));
        return s.toString();
    }

    static String err(Throwable e) {
        if (e instanceof ErrnoException) return OsConstants.errnoName(((ErrnoException) e).errno) + " (" + e.getMessage() + ")";
        return e.toString();
    }

    void testTree(Uri tree) {
        ContentResolver cr = getContentResolver();
        String rootId = DocumentsContract.getTreeDocumentId(tree);
        String rootPath = guessPath(rootId);
        info("tree docId=" + rootId + " -> guessed path " + rootPath);

        // ---- T1: plain POSIX path access to the granted folder (what KOReader does today) ----
        if (rootPath != null) {
            File dir = new File(rootPath);
            String[] names = dir.list();
            String m = "T1 path listdir(" + rootPath + "): exists=" + dir.exists() + " canRead=" + dir.canRead()
                    + " entries=" + (names == null ? "null" : names.length);
            if (names != null && names.length > 0) pass(m); else fail(m);
        }

        // ---- T2: SAF listing (DocumentsContract), recursive, timed ----
        List<Doc> files = new ArrayList<>();
        int[] dirs = {0};
        long t0 = System.nanoTime();
        walk(cr, tree, rootId, "", files, dirs, 0);
        long ms = (System.nanoTime() - t0) / 1000000;
        int books = 0;
        for (Doc d : files) if (isBook(d.name)) books++;
        (files.isEmpty() ? (Runnable) () -> fail("T2 SAF walk found no files") : (Runnable) () -> {}).run();
        info("T2 SAF walk: " + dirs[0] + " dirs, " + files.size() + " files (" + books + " books) in " + ms + " ms"
                + (files.isEmpty() ? "" : String.format(" = %.2f ms/entry", ms / (double) (files.size() + dirs[0]))));

        // ---- T3..T6 on up to 3 book files ----
        int tested = 0;
        for (Doc d : files) {
            if (!isBook(d.name) || d.size <= 0) continue;
            if (++tested > 3) break;
            testRead(cr, tree, rootPath, d);
        }
        if (tested == 0) fail("no book-like files (epub/pdf/...) under the tree to test reads");

        // ---- T7: cost of opening many fds through the provider ----
        int n = 0;
        t0 = System.nanoTime();
        for (Doc d : files) {
            if (n >= 50) break;
            try (ParcelFileDescriptor p = cr.openFileDescriptor(DocumentsContract.buildDocumentUriUsingTree(tree, d.id), "r")) {
                n++;
            } catch (Exception e) {
                break;
            }
        }
        if (n > 0) info(String.format("T7 openFileDescriptor x%d: %.1f ms each", n, (System.nanoTime() - t0) / 1e6 / n));

        // ---- T8: write: create a sidecar-like file in the tree and write via /proc/self/fd ----
        testWrite(cr, tree, rootId, rootPath);
    }

    void testRead(ContentResolver cr, Uri tree, String rootPath, Doc d) {
        info("--- file " + d.rel + " (" + d.size + " bytes, " + d.mime + ")");
        Uri uri = DocumentsContract.buildDocumentUriUsingTree(tree, d.id);

        // T3: direct path open (no fd from the provider)
        if (rootPath != null) {
            String p = rootPath + "/" + d.rel;
            try {
                FileDescriptor fd = Os.open(p, OsConstants.O_RDONLY, 0);
                Os.close(fd);
                pass("T3 open(direct path) " + p);
            } catch (Throwable e) {
                fail("T3 open(direct path) " + p + ": " + err(e));
            }
        }

        try (ParcelFileDescriptor pfd = cr.openFileDescriptor(uri, "r")) {
            int fdnum = pfd.getFd();
            String proc = "/proc/self/fd/" + fdnum;
            String target = null;
            try {
                target = Os.readlink(proc);
                info("T4 readlink(" + proc + ") = " + target);
            } catch (Throwable e) {
                fail("T4 readlink " + err(e));
            }
            // T4b: is the provider fd a FUSE fd or a lower-fs fd? fstat on the given fd
            try {
                StructStat st = Os.fstat(pfd.getFileDescriptor());
                info("T4b fstat(provider fd): size=" + st.st_size + " dev=" + st.st_dev + " ino=" + st.st_ino);
            } catch (Throwable e) {
                fail("T4b fstat " + err(e));
            }

            // T5: reopen via the /proc/self/fd/N magic link (how unmodified native code would get in)
            try {
                FileDescriptor fd2 = Os.open(proc, OsConstants.O_RDONLY, 0);
                byte[] buf = new byte[8];
                int r = Os.read(fd2, buf, 0, 8);
                StructStat st = Os.fstat(fd2);
                Os.close(fd2);
                pass("T5 open(\"" + proc + "\") + read: " + r + " bytes magic=" + hex(buf, r) + " size=" + st.st_size);
            } catch (Throwable e) {
                fail("T5 open(\"" + proc + "\"): " + err(e));
            }
            // T5b: java.io (fopen-style) on the same magic path
            try (FileInputStream in = new FileInputStream(proc)) {
                byte[] buf = new byte[4];
                int r = in.read(buf);
                pass("T5b FileInputStream(" + proc + ") read " + r + " bytes; File.length()=" + new File(proc).length());
            } catch (Throwable e) {
                fail("T5b FileInputStream(" + proc + "): " + err(e));
            }
            // T5c: reopen the readlink target path directly
            if (target != null && target.startsWith("/")) {
                try {
                    FileDescriptor fd3 = Os.open(target, OsConstants.O_RDONLY, 0);
                    Os.close(fd3);
                    pass("T5c open(readlink target) " + target);
                } catch (Throwable e) {
                    fail("T5c open(readlink target) " + target + ": " + err(e));
                }
            }

            // T6: fd-only operations on a dup()ed fd: pread at the end, lseek, mmap
            try {
                FileDescriptor dfd = Os.dup(pfd.getFileDescriptor());
                byte[] buf = new byte[16];
                long off = Math.max(0, d.size - 16);
                int r = Os.pread(dfd, buf, 0, 16, off);
                long end = Os.lseek(dfd, 0, OsConstants.SEEK_END);
                long len = Math.min(d.size, 1 << 20);
                long addr = Os.mmap(0, len, OsConstants.PROT_READ, OsConstants.MAP_PRIVATE, dfd, 0);
                Os.munmap(addr, len);
                Os.close(dfd);
                pass("T6 dup+pread(end) " + r + " bytes, lseek(END)=" + end + ", mmap " + len + " bytes ok");
            } catch (Throwable e) {
                fail("T6 dup/pread/mmap: " + err(e));
            }
        } catch (Throwable e) {
            fail("openFileDescriptor(" + uri + ", r): " + err(e));
        }
    }

    void testWrite(ContentResolver cr, Uri tree, String rootId, String rootPath) {
        info("--- write tests");
        Uri parent = DocumentsContract.buildDocumentUriUsingTree(tree, rootId);
        Uri created = null;
        try {
            created = DocumentsContract.createDocument(cr, parent, "application/octet-stream", "koreader-saf-spike.tmp");
            if (created == null) {
                fail("T8 createDocument returned null");
                return;
            }
            pass("T8 createDocument " + created);
            try (ParcelFileDescriptor pfd = cr.openFileDescriptor(created, "rw")) {
                String proc = "/proc/self/fd/" + pfd.getFd();
                byte[] msg = "hello from koreader spike\n".getBytes();
                try {
                    FileDescriptor w = Os.open(proc, OsConstants.O_RDWR, 0);
                    Os.write(w, msg, 0, msg.length);
                    Os.fsync(w);
                    Os.close(w);
                    pass("T8b open(\"" + proc + "\", O_RDWR) + write + fsync");
                } catch (Throwable e) {
                    fail("T8b open(\"" + proc + "\", O_RDWR): " + err(e));
                    try {
                        Os.pwrite(pfd.getFileDescriptor(), msg, 0, msg.length, 0);
                        pass("T8c pwrite on provider fd directly");
                    } catch (Throwable e2) {
                        fail("T8c pwrite on provider fd: " + err(e2));
                    }
                }
                // T8d: rename-into-place pattern (KOReader writes sidecars as tmp + rename)
                try {
                    Uri renamed = DocumentsContract.renameDocument(cr, created, "koreader-saf-spike-renamed.tmp");
                    if (renamed != null) created = renamed;
                    pass("T8d renameDocument -> " + created);
                } catch (Throwable e) {
                    fail("T8d renameDocument: " + err(e));
                }
            }
            if (rootPath != null) {
                String p = rootPath + "/koreader-saf-spike-renamed.tmp";
                try {
                    FileDescriptor fd = Os.open(p, OsConstants.O_RDONLY, 0);
                    Os.close(fd);
                    pass("T8e open(direct path) of a file we created via SAF: " + p);
                } catch (Throwable e) {
                    fail("T8e open(direct path) of a file we created via SAF: " + err(e));
                }
                String q = rootPath + "/koreader-saf-spike-direct.tmp";
                try {
                    FileDescriptor fd = Os.open(q, OsConstants.O_CREAT | OsConstants.O_WRONLY, 0644);
                    Os.close(fd);
                    Os.remove(q);
                    pass("T8f create via direct path: " + q);
                } catch (Throwable e) {
                    fail("T8f create via direct path: " + err(e));
                }
            }
        } catch (Throwable e) {
            fail("T8 write tests: " + err(e));
        } finally {
            if (created != null) {
                try {
                    DocumentsContract.deleteDocument(cr, created);
                    info("T8 cleanup deleted " + created);
                } catch (Throwable e) {
                    fail("T8 cleanup deleteDocument: " + err(e));
                }
            }
        }
    }
}
