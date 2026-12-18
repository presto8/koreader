// Host-side test of safshim.c on the device (adb shell). Links with the same --wrap flags.
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

const char *ko_saf_register(int fd, const char *name);

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s file\n", argv[0]); return 2; }
    int src = open(argv[1], O_RDONLY);  /* goes through __wrap_open (non-/saf/ path) */
    if (src < 0) { perror("open src"); return 1; }
    const char *p = ko_saf_register(src, "book.epub");
    char fddir[64]; snprintf(fddir, sizeof(fddir), "/saf/.fd/%d/", src);
    printf("virtual path: %s\n", p);

    struct stat st;
    printf("stat: %d size=%lld\n", stat(p, &st), (long long) st.st_size);

    int fd = open(p, O_RDONLY | O_CLOEXEC);
    printf("open: %d\n", fd);
    if (fd >= 0) {
        struct stat fst; fstat(fd, &fst);
        char buf[4] = {0};
        off_t end = lseek(fd, 0, SEEK_END);
        lseek(fd, 0, SEEK_SET);
        ssize_t r = read(fd, buf, 4);
        printf("fstat size=%lld lseek_end=%lld read=%zd magic=%02x%02x%02x%02x\n",
               (long long) fst.st_size, (long long) end, r, buf[0] & 0xff, buf[1] & 0xff, buf[2] & 0xff, buf[3] & 0xff);
        close(fd);
    }
    FILE *f = fopen(p, "rb");
    printf("fopen: %p\n", (void *) f);
    if (f) {
        char b2[2]; size_t n = fread(b2, 1, 2, f);
        printf("fread=%zu '%c%c'\n", n, b2[0], b2[1]);
        fclose(f);
    }
    printf("access R: %d  W: %d\n", access(p, R_OK), access(p, W_OK));
    printf("open unknown: %d\n", open("/saf/.fd/999/nope", O_RDONLY));

    /* crengine-style: opendir(dirname) + stat(entry) + open(dirname/entry) */
    char dir[64];
    snprintf(dir, sizeof(dir), "/saf/.fd/%d/", src);
    struct stat dst;
    printf("stat(dir): %d isdir=%d\n", stat(dir, &dst), S_ISDIR(dst.st_mode));
    DIR *d = opendir(dir);
    printf("opendir: %p\n", (void *) d);
    if (d) {
        struct dirent *e;
        while ((e = readdir(d)) != NULL) {
            char full[512];
            snprintf(full, sizeof(full), "%s%s", dir, e->d_name);
            struct stat es;
            int sr = stat(full, &es);
            int of = open(full, O_RDONLY);
            printf("  entry '%s' type=%d stat=%d size=%lld open=%d\n", e->d_name, e->d_type, sr, (long long) es.st_size, of);
            if (of >= 0) close(of);
        }
        printf("closedir: %d\n", closedir(d));
    }
    DIR *real = opendir("/data/local/tmp");
    int n = 0;
    if (real) { while (readdir(real)) n++; closedir(real); }
    printf("real opendir entries: %d\n", n);
    return 0;
}
