/* SPDX-License-Identifier: GPL-2.0-or-later */
/* This executable only creates a NEW regular image with O_EXCL. No device nodes. */
#include "ntfs_bridge.h"
#include <assert.h>
#include <errno.h>
#include <limits.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL line %d: %s (errno=%d %s)\n", __LINE__, #x, errno, strerror(errno)); exit(1); } } while (0)
struct image { int fd; unsigned reads, writes, flushes; int fail_flush, fail_writes, fail_reads; };
extern int nk_test_fail_move_after_backup;
extern long long nk_test_recount_free(nk_volume *v);
static long long image_read(void *ctx, void *buf, long long count, long long offset) {
    struct image *im = ctx; im->reads++;
    if (im->fail_reads) { errno = EIO; return -1; }
    return pread(im->fd, buf, (size_t)count, offset);
}
static long long image_write(void *ctx, const void *buf, long long count, long long offset) {
    struct image *im = ctx; im->writes++;
    if (im->fail_writes) { errno = EIO; return -1; }
    return pwrite(im->fd, buf, (size_t)count, offset);
}
static int image_sync(void *ctx) {
    struct image *im = ctx; im->flushes++;
    if (im->fail_flush) { errno = EIO; return -1; }
    return fsync(im->fd);
}
static int count_entry(void *ctx, const nk_dirent *entry) {
    CHECK(entry->name && *entry->name);
    CHECK(!strncmp(entry->name, "Entry-", 6) && strstr(entry->name, ".TxT"));
    (*(unsigned *)ctx)++;
    return 0;
}
struct page_entries { unsigned seen[200]; unsigned total, count, limit; uint64_t cookie; };
static int page_entry(void *ctx, const nk_dirent *entry) {
    struct page_entries *page = ctx;
    int index = -1;
    CHECK(sscanf(entry->name, "Entry-%d.TxT", &index) == 1 && index >= 0 && index < 200);
    CHECK(!page->seen[index] && entry->next_cookie > page->cookie);
    page->seen[index] = 1; page->total++; page->count++; page->cookie = entry->next_cookie;
    return page->count == page->limit;
}
static void verify_pages(nk_volume *v) {
    const unsigned limits[] = {1, 2, 7, 13, 31};
    for (unsigned variant = 0; variant < sizeof(limits) / sizeof(limits[0]); variant++) {
        struct page_entries page = {.limit = limits[variant]};
        for (unsigned iteration = 0; iteration < 201; iteration++) {
            page.count = 0;
            int result = nk_list_from(v, "/many", page.cookie, page_entry, &page);
            if (result) fprintf(stderr, "Pagination failed: limit=%u iteration=%u cookie=%llu total=%u count=%u\n", page.limit, iteration, (unsigned long long)page.cookie, page.total, page.count);
            CHECK(!result);
            if (!page.count) break;
        }
        CHECK(page.total == 200 && page.count == 0);
    }
}
struct directory_read_count {
    nk_volume *volume;
    unsigned entries;
};
static int legacy_fskit_entry(void *ctx, const nk_dirent *entry) {
    struct directory_read_count *count = ctx;
    char path[64];
    nk_stat st;
    CHECK(snprintf(path, sizeof(path), "/many/%s", entry->name) < (int)sizeof(path));
    /* The former FSKit adapter resolved the child twice and its parent once. */
    CHECK(!nk_stat_path(count->volume, path, &st));
    CHECK(!nk_stat_path(count->volume, path, &st));
    CHECK(!nk_stat_path(count->volume, "/many", &st));
    count->entries++;
    return 0;
}
static void verify_directory_read_cost(nk_volume *v, struct image *im) {
    struct directory_read_count legacy = { .volume = v };
    unsigned before = im->reads;
    CHECK(!nk_list(v, "/many", legacy_fskit_entry, &legacy) && legacy.entries == 200);
    unsigned legacy_reads = im->reads - before;
    unsigned entries = 0;
    before = im->reads;
    CHECK(!nk_list_directory_page(v, "/many", 0, 1, count_entry, &entries) && entries == 200);
    unsigned attribute_reads = im->reads - before;
    entries = 0;
    before = im->reads;
    CHECK(!nk_list_directory_page(v, "/many", 0, 0, count_entry, &entries) && entries == 200);
    unsigned name_reads = im->reads - before;
    CHECK(name_reads < attribute_reads && attribute_reads < legacy_reads);
    printf("PASS directory block reads for 200 entries: previous=%u indexed-attributes=%u names-only=%u\n",
           legacy_reads, attribute_reads, name_reads);
}
struct expected_names { const char **names; unsigned count, seen; int stop; nk_volume *volume; };
static int exact_entry(void *ctx, const nk_dirent *entry) {
    struct expected_names *expected = ctx;
    CHECK(expected->count < 32);
    unsigned i;
    for (i = 0; i < expected->count; i++)
        if (!strcmp(entry->name, expected->names[i])) break;
    if (i == expected->count) fprintf(stderr, "Unexpected directory spelling: %s\n", entry->name);
    CHECK(i < expected->count && !(expected->seen & (1u << i)));
    expected->seen |= 1u << i;
    /* Case-insensitive lookups must work even inside an enumeration callback. */
    nk_stat st;
    CHECK(!nk_stat_path(expected->volume, "/CASE-PROOF/mIxEd.TxT", &st));
    return expected->stop;
}
struct indexed_entries {
    const char **names;
    nk_stat expected[3];
    unsigned seen;
    int include_attributes;
};
static int verify_indexed_entry(void *ctx, const nk_dirent *entry) {
    struct indexed_entries *entries = ctx;
    unsigned index;
    for (index = 0; index < 3; index++)
        if (!strcmp(entry->name, entries->names[index])) break;
    CHECK(index < 3 && !(entries->seen & (1u << index)));
    entries->seen |= 1u << index;
    const nk_stat *expected = &entries->expected[index];
    CHECK(entry->inode == expected->inode && entry->is_dir == expected->is_dir);
    if (entries->include_attributes) {
        CHECK(entry->attributes && entry->size == expected->size);
        CHECK(!memcmp(entry->attributes, expected, sizeof(*expected)));
    } else {
        CHECK(!entry->attributes && entry->size == 0);
    }
    return 0;
}
static void verify_case_listing(nk_volume *v) {
    /* NTFS-3G's macOS UTF-8 conversion returns decomposed Unicode. */
    const char *names[] = { "MiXeD.txt", "Gru\xcc\x88sse-文件.TXT", "NestedFolder" };
    struct expected_names expected = { names, 3, 0, 0, v };
    CHECK(!nk_list(v, "/CASE-PROOF", exact_entry, &expected));
    CHECK(expected.seen == 7);
    expected.seen = 0; expected.stop = 1;
    CHECK(!nk_list(v, "/case-proof", exact_entry, &expected));
    CHECK(expected.seen && !(expected.seen & (expected.seen - 1)));
    CHECK(nk_list(v, "/case-proof/mixed.txt", exact_entry, &expected) == -1);
    nk_stat st;
    CHECK(!nk_stat_path(v, "/CASE-PROOF/MIXED.TXT", &st));
    struct indexed_entries indexed = { .names = names };
    for (unsigned index = 0; index < 3; index++) {
        char path[128];
        CHECK(snprintf(path, sizeof(path), "/case-proof/%s", names[index]) < (int)sizeof(path));
        CHECK(!nk_stat_path(v, path, &indexed.expected[index]));
    }
    for (int include = 0; include <= 1; include++) {
        indexed.include_attributes = include;
        indexed.seen = 0;
        CHECK(!nk_list_directory_page(v, "/case-proof", 0, include, verify_indexed_entry, &indexed));
        CHECK(indexed.seen == 7);
    }
}
static nk_volume *mount_image(nk_io *io) {
    char error[512] = {0};
    nk_volume *v = nk_mount_io(io, error, sizeof(error));
    if (!v) fprintf(stderr, "%s\n", error);
    CHECK(v);
    return v;
}
static void verify(nk_volume *v, const char *path, const void *expected, size_t length) {
    char *readback = malloc(length ? length : 1);
    CHECK(readback);
    CHECK(nk_read(v, path, 0, length, readback) == (long long)length);
    CHECK(!memcmp(readback, expected, length));
    free(readback);
}

static int find_link(void *ctx, const nk_dirent *entry) {
    if (strcmp(entry->name, "relative-link")) return 0;
    CHECK(!entry->is_dir && entry->is_symlink);
    if (entry->attributes) CHECK(entry->attributes->is_symlink && !entry->attributes->koio_ok);
    *(int *)ctx = 1;
    return 1;
}

int main(int argc, char **argv) {
    CHECK(argc == 3 || (argc == 4 && !strcmp(argv[3], "--clean"))); /* new image path, mkntfs executable */
    struct image im = { .fd = open(argv[1], O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0600) };
    CHECK(im.fd >= 0);
    struct stat st;
    CHECK(!fstat(im.fd, &st) && S_ISREG(st.st_mode) && st.st_nlink == 1);
    const long long capacity = 64LL * 1024 * 1024;
    CHECK(!ftruncate(im.fd, capacity));
    pid_t child = fork();
    CHECK(child >= 0);
    if (!child) {
        execl(argv[2], argv[2], "-F", "-Q", "-L", "OC-NTFS-TEST", argv[1], (char *)NULL);
        _exit(127);
    }
    int status = 0;
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    nk_io io = { .ctx = &im, .pread = image_read, .pwrite = image_write,
                 .sync = image_sync, .size = capacity, .readonly = 0 };
    nk_volume *v = mount_image(&io);
    long long stat_total, stat_free, stat_after; int stat_cluster;
    CHECK(!nk_statvfs(v, &stat_total, &stat_free, &stat_cluster) && stat_total > 0 && stat_free > 0 && stat_cluster > 0);
    unsigned stat_reads = im.reads;
    for (int i = 0; i < 100; i++) CHECK(!nk_statvfs(v, NULL, NULL, NULL));
    CHECK(im.reads == stat_reads);
    CHECK(!nk_create(v, "/", "statfs-proof.bin"));
    unsigned char *stat_payload = malloc(1024 * 1024);
    CHECK(stat_payload); memset(stat_payload, 0x35, 1024 * 1024);
    CHECK(nk_write(v, "/statfs-proof.bin", 0, 1024 * 1024, stat_payload) == 1024 * 1024);
    free(stat_payload);
    CHECK(!nk_statvfs(v, NULL, &stat_after, NULL) && stat_after <= stat_free - 1024 * 1024);
    CHECK(stat_after == nk_test_recount_free(v));
    CHECK(!nk_delete(v, "/statfs-proof.bin"));
    CHECK(!nk_statvfs(v, NULL, &stat_after, NULL) && stat_after == nk_test_recount_free(v));
    puts("PASS statfs: repeated queries avoid bitmap reads; allocation/delete keep cached free space accurate");
    CHECK(!nk_create(v, "/", "hello.txt"));
    CHECK(nk_write(v, "/hello.txt", 0, 13, "Hello NTFS!\r\n") == 13);
    verify(v, "/hello.txt", "Hello NTFS!\r\n", 13);
    puts("PASS create, write, read small file");

    const char *link_target = "../données/Gru\314\210sse 日本語.txt";
    char link_result[PATH_MAX];
    CHECK(!nk_symlink(v, "/", "relative-link", link_target));
    CHECK(!nk_readlink(v, "/relative-link", link_result, sizeof(link_result)));
    CHECK(!strcmp(link_result, link_target));
    nk_stat link_attributes;
    CHECK(!nk_stat_path(v, "/relative-link", &link_attributes));
    CHECK(link_attributes.is_symlink && !link_attributes.is_dir && !link_attributes.koio_ok);
    CHECK(link_attributes.size == (long long)strlen(link_target));
    int found_link = 0;
    CHECK(!nk_list_directory_page(v, "/", 0, 0, find_link, &found_link) && found_link);
    found_link = 0;
    CHECK(!nk_list_directory_page(v, "/", 0, 1, find_link, &found_link) && found_link);
    CHECK(nk_symlink(v, "/", "relative-link", "/different") == -1 && errno == EEXIST);
    CHECK(nk_symlink(v, "/", "invalid-link", "") == -1 && errno == EINVAL);
    CHECK(nk_symlink(v, "/", "invalid-link", "\xff") == -1 && errno == EILSEQ);
    CHECK(nk_readlink(v, "/hello.txt", link_result, sizeof(link_result)) == -1 && errno == EINVAL);
    CHECK(nk_readlink(v, "/relative-link", link_result, 2) == -1 && errno == ENAMETOOLONG);
    CHECK(nk_read(v, "/relative-link", 0, 1, link_result) == -1);
    CHECK(nk_write(v, "/relative-link", 0, 1, "x") == -1);
    CHECK(nk_truncate(v, "/relative-link", 1) == -1);
    CHECK(!nk_readlink(v, "/relative-link", link_result, sizeof(link_result)) && !strcmp(link_result, link_target));
    CHECK(!nk_symlink(v, "/", "absolute-link", "/nonexistent/test"));
    CHECK(!nk_readlink(v, "/absolute-link", link_result, sizeof(link_result)) &&
          !strcmp(link_result, "/nonexistent/test"));
    CHECK(!nk_delete(v, "/absolute-link"));
    CHECK(nk_readlink(v, "/absolute-link", link_result, sizeof(link_result)) == -1 && errno == ENOENT);
    puts("PASS link creation, exact UTF-8 target, metadata, listing, collision and raw-write refusal");

    nk_stat hardlink_source, hardlink_alias, hardlink_directory;
    CHECK(!nk_create(v, "/", "hardlink-source.txt"));
    CHECK(nk_write(v, "/hardlink-source.txt", 0, 4, "test") == 4);
    CHECK(!nk_stat_path(v, "/hardlink-source.txt", &hardlink_source));
    CHECK(hardlink_source.reference && hardlink_source.link_count == 1);
    unsigned char claim[NK_PUBLICATION_CLAIM_SIZE], claim_readback[NK_PUBLICATION_CLAIM_SIZE];
    for (size_t i = 0; i < sizeof(claim); ++i) claim[i] = (unsigned char)i;
    CHECK(nk_publication_claim(v, "/hardlink-source.txt", hardlink_source.reference,
          NK_CLAIM_READ, claim_readback, sizeof(claim_readback)) == -1 && errno == ENOATTR);
    CHECK(!nk_publication_claim(v, "/hardlink-source.txt", hardlink_source.reference,
          NK_CLAIM_CREATE, claim, sizeof(claim)));
    CHECK(nk_publication_claim(v, "/hardlink-source.txt", hardlink_source.reference,
          NK_CLAIM_CREATE, claim, sizeof(claim)) == -1 && errno == EEXIST);
    CHECK(!nk_mkdir(v, "/", "aliases"));
    CHECK(!nk_stat_path(v, "/aliases", &hardlink_directory));
    CHECK(!nk_hardlink(v, "/hardlink-source.txt", hardlink_source.reference, "/aliases", "copy.txt"));
    CHECK(!nk_stat_path(v, "/aliases/copy.txt", &hardlink_alias));
    CHECK(hardlink_alias.reference == hardlink_source.reference && hardlink_alias.link_count == 2);
    CHECK(!nk_publication_claim(v, "/aliases/copy.txt", hardlink_alias.reference,
          NK_CLAIM_READ, claim_readback, sizeof(claim_readback)));
    CHECK(!memcmp(claim, claim_readback, sizeof(claim)));
    claim[0] = 0xff;
    CHECK(nk_publication_claim(v, "/aliases/copy.txt", hardlink_alias.reference ^ (1ULL << 48),
          NK_CLAIM_REPLACE, claim, sizeof(claim)) == -1 && errno == ESTALE);
    CHECK(!nk_publication_claim(v, "/aliases/copy.txt", hardlink_alias.reference,
          NK_CLAIM_REPLACE, claim, sizeof(claim)));
    CHECK(nk_write(v, "/aliases/copy.txt", 0, 4, "link") == 4);
    verify(v, "/hardlink-source.txt", "link", 4);
    CHECK(nk_hardlink(v, "/hardlink-source.txt", hardlink_source.reference, "/aliases", "COPY.TXT") == -1 &&
          errno == EEXIST);
    CHECK(nk_hardlink(v, "/hardlink-source.txt", hardlink_source.reference ^ (1ULL << 48),
          "/aliases", "stale.txt") == -1 && errno == ESTALE);
    CHECK(nk_stat_path(v, "/aliases/stale.txt", &hardlink_alias) == -1 && errno == ENOENT);
    CHECK(nk_hardlink(v, "/aliases", hardlink_directory.reference, "/", "directory-alias") == -1 &&
          errno == EPERM);
    char hardlink_recovery[4096];
    CHECK(!nk_move(v, "/hardlink-source.txt", "/aliases", "copy.txt", 1,
                   hardlink_recovery, sizeof(hardlink_recovery)));
    CHECK(!nk_stat_path(v, "/hardlink-source.txt", &hardlink_alias));
    CHECK(hardlink_alias.reference == hardlink_source.reference && hardlink_alias.link_count == 2);
    CHECK(!nk_move(v, "/aliases/copy.txt", "/aliases", "COPY.TXT", 1,
                   hardlink_recovery, sizeof(hardlink_recovery)));
    CHECK(!nk_stat_path(v, "/aliases/COPY.TXT", &hardlink_alias));
    CHECK(hardlink_alias.reference == hardlink_source.reference && hardlink_alias.link_count == 2);
    CHECK(!nk_delete(v, "/hardlink-source.txt"));
    CHECK(!nk_stat_path(v, "/aliases/copy.txt", &hardlink_alias));
    CHECK(hardlink_alias.reference == hardlink_source.reference && hardlink_alias.link_count == 1);
    verify(v, "/aliases/copy.txt", "link", 4);
    CHECK(!nk_hardlink(v, "/relative-link", link_attributes.reference, "/aliases", "symbolic"));
    CHECK(!nk_publication_claim(v, "/relative-link", link_attributes.reference,
          NK_CLAIM_CREATE, claim, sizeof(claim)));
    CHECK(!nk_stat_path(v, "/aliases/symbolic", &hardlink_alias));
    CHECK(hardlink_alias.is_symlink && hardlink_alias.reference == link_attributes.reference &&
          hardlink_alias.link_count == 2);
    CHECK(!nk_readlink(v, "/aliases/symbolic", link_result, sizeof(link_result)) &&
          !strcmp(link_result, link_target));
    CHECK(!nk_publication_claim(v, "/aliases/symbolic", hardlink_alias.reference,
          NK_CLAIM_READ, claim_readback, sizeof(claim_readback)));
    CHECK(!memcmp(claim, claim_readback, sizeof(claim)));
    CHECK(!nk_publication_claim(v, "/aliases/symbolic", hardlink_alias.reference,
          NK_CLAIM_DELETE, NULL, 0));
    CHECK(nk_publication_claim(v, "/relative-link", link_attributes.reference,
          NK_CLAIM_READ, claim_readback, sizeof(claim_readback)) == -1 && errno == ENOATTR);
    CHECK(!nk_delete(v, "/aliases/symbolic"));
    CHECK(!nk_readlink(v, "/relative-link", link_result, sizeof(link_result)) &&
          !strcmp(link_result, link_target));
    puts("PASS hardlink identity, shared data, collision, stale reference, unlink and symbolic target");
    puts("PASS inode publication claim survives aliasing and preserves file data and symbolic target");

    CHECK(!nk_create(v, "/", "timestamps.txt"));
    nk_times dates = { .valid = NK_TIME_ACCESS | NK_TIME_MODIFY | NK_TIME_CHANGE | NK_TIME_BIRTH,
        .access = {1600000000, 123456789}, .modify = {1500000000, 987654321},
        .change = {1700000000, 765432100}, .birth = {1234567890, 234567890} };
    CHECK(!nk_set_times(v, "/timestamps.txt", &dates));
    nk_stat dated;
    CHECK(!nk_stat_path(v, "/timestamps.txt", &dated));
    CHECK(dated.atime == 1600000000 && dated.atime_nsec == 123456700);
    CHECK(dated.mtime == 1500000000 && dated.mtime_nsec == 987654300);
    CHECK(dated.ctime == 1700000000 && dated.ctime_nsec == 765432100);
    CHECK(dated.btime == 1234567890 && dated.btime_nsec == 234567800);
    CHECK(!nk_create(v, "/", "pre-1970.txt"));
    nk_times historical = {.valid = NK_TIME_BIRTH, .birth = {-1, 234567890}};
    CHECK(!nk_set_times(v, "/pre-1970.txt", &historical));
    CHECK(!nk_stat_path(v, "/pre-1970.txt", &dated));
    CHECK(dated.btime == -1 && dated.btime_nsec == 234567800);
    dates.valid = NK_TIME_MODIFY; dates.modify = (nk_timestamp){1500000001, 456789123};
    CHECK(!nk_set_times(v, "/timestamps.txt", &dates));
    CHECK(!nk_stat_path(v, "/timestamps.txt", &dated));
    CHECK(dated.atime == 1600000000 && dated.atime_nsec == 123456700);
    CHECK(dated.btime == 1234567890 && dated.btime_nsec == 234567800);
    CHECK(dated.mtime == 1500000001 && dated.mtime_nsec == 456789100);
    CHECK(dated.ctime > 1700000000);
    unsigned time_writes = im.writes;
    dates.valid = 1u << 31;
    CHECK(nk_set_times(v, "/timestamps.txt", &dates) == -1 && errno == EINVAL);
    dates.valid = NK_TIME_MODIFY; dates.modify.nanoseconds = -1;
    CHECK(nk_set_times(v, "/timestamps.txt", &dates) == -1 && errno == EINVAL);
    dates.modify.nanoseconds = 1000000000;
    CHECK(nk_set_times(v, "/timestamps.txt", &dates) == -1 && errno == EINVAL);
    dates.modify = (nk_timestamp){INT64_MAX, 0};
    CHECK(nk_set_times(v, "/timestamps.txt", &dates) == -1 && errno == EOVERFLOW);
    dates.modify = (nk_timestamp){-11644473601LL, 0};
    CHECK(nk_set_times(v, "/timestamps.txt", &dates) == -1 && errno == EOVERFLOW);
    dates.modify = (nk_timestamp){1500000001, 456789100};
    CHECK(nk_set_times(v, "/$MFT", &dates) == -1 && errno == EPERM);
    CHECK(nk_set_times(v, "/timestamps.txt", NULL) == -1 && errno == EINVAL);
    CHECK(nk_set_times(NULL, "/timestamps.txt", &dates) == -1 && errno == EINVAL);
    CHECK(im.writes == time_writes);
    puts("PASS timestamps: 100ns precision, pre-1970 fractions, partial updates, overflow/invalid/system-file refusal without writes");
    im.fail_writes = 1; dates.modify.seconds++;
    CHECK(nk_set_times(v, "/timestamps.txt", &dates) == -1);
    im.fail_writes = 0; dates.modify.seconds--;
    CHECK(!nk_set_times(v, "/timestamps.txt", &dates));
    puts("PASS timestamp metadata write failure propagates; subsequent explicit update succeeds");

    CHECK(!nk_mkdir(v, "/", "Grüsse-文件"));
    CHECK(!nk_create(v, "/Grüsse-文件", "données.txt"));
    CHECK(nk_write(v, "/Grüsse-文件/données.txt", 0, 7, "Unicode") == 7);
    verify(v, "/Grüsse-文件/données.txt", "Unicode", 7);
    CHECK(nk_create(v, "/", "HELLO.TXT") == -1 && errno == EEXIST);
    CHECK(nk_create(v, "/", "../escape") == -1);
    CHECK(nk_create(v, "/", "bad:name") == -1);
    puts("PASS Unicode, case-insensitive collision, invalid names");

    CHECK(!nk_mkdir(v, "/", "case-proof"));
    CHECK(!nk_create(v, "/case-proof", "MiXeD.txt"));
    CHECK(!nk_create(v, "/case-proof", "Grüsse-文件.TXT"));
    CHECK(!nk_mkdir(v, "/case-proof", "NestedFolder"));
    char stored_name[1021];
    CHECK(!nk_lookup_name(v, "/case-proof", "mixed.TXT", stored_name, sizeof(stored_name)));
    CHECK(!strcmp(stored_name, "MiXeD.txt"));
    CHECK(!nk_lookup_name(v, "/case-proof", "grüsse-文件.txt", stored_name, sizeof(stored_name)));
    CHECK(!strcmp(stored_name, "Gru\xcc\x88sse-文件.TXT"));
    CHECK(nk_lookup_name(v, "/case-proof", "missing", stored_name, sizeof(stored_name)) == -1 && errno == ENOENT);
    CHECK(nk_lookup_name(v, "/case-proof", "Mixed.txt", stored_name, 4) == -1 && errno == ERANGE);
    verify_case_listing(v);
    CHECK(nk_create(v, "/CASE-PROOF", "MIXED.TXT") == -1 && errno == EEXIST);
    puts("PASS exact mixed-case/Unicode listing, early stop, error path, callback lookup and collision protection");

    // Windows rc22 regression: old payload must not leak through a partial
    // allocation after truncate. Exercise the same offset on the Mac engine.
    {
        const size_t offset = 73728;
        unsigned char *gap = calloc(offset + 11, 1);
        CHECK(gap);
        CHECK(!nk_create(v, "/", "sparse-test.bin"));
        CHECK(nk_write(v, "/sparse-test.bin", offset, 8, "previous") == 8);
        CHECK(!nk_truncate(v, "/sparse-test.bin", 0));
        CHECK(nk_write(v, "/sparse-test.bin", offset + 8, 3, "end") == 3);
        memcpy(gap + offset + 8, "end", 3);
        verify(v, "/sparse-test.bin", gap, offset + 11);
        CHECK(nk_write(v, "/sparse-test.bin", offset + 9, 1, "X") == 1);
        gap[offset + 9] = 'X';
        CHECK(!nk_sync(v));
        verify(v, "/sparse-test.bin", gap, offset + 11);
        CHECK(!nk_delete(v, "/sparse-test.bin"));
        free(gap);
        puts("PASS offset 73728 zero gap after truncate, partial rewrite preserves neighbours");
    }

    const size_t large_size = 2 * 1024 * 1024 + 37;
    unsigned char *large = malloc(large_size);
    CHECK(large);
    for (size_t i = 0; i < large_size; i++) large[i] = (unsigned char)(i * 17);
    CHECK(!nk_create(v, "/", "large.bin"));
    CHECK(nk_write(v, "/large.bin", 0, large_size, large) == (long long)large_size);
    verify(v, "/large.bin", large, large_size);
    CHECK(!nk_truncate(v, "/large.bin", 500));
    CHECK(!nk_truncate(v, "/large.bin", 8192));
    unsigned char extended[8192] = {0};
    memcpy(extended, large, 500);
    verify(v, "/large.bin", extended, sizeof(extended));
    puts("PASS nonresident data, shrink, grow with zero-filled extension");

    CHECK(!nk_rename(v, "/Grüsse-文件", "/", "Moved"));
    verify(v, "/Moved/données.txt", "Unicode", 7);
    CHECK(nk_delete(v, "/Moved") == -1 && errno == ENOTEMPTY);
    CHECK(nk_rename(v, "/Moved", "/Moved", "cycle") == -1);
    CHECK(nk_rename(v, "/hello.txt", "/", "large.bin") == -1 && errno == EEXIST);
    verify(v, "/hello.txt", "Hello NTFS!\r\n", 13);
    verify(v, "/large.bin", extended, sizeof(extended));
    CHECK(!nk_create(v, "/", "delete-me"));
    CHECK(!nk_delete(v, "/delete-me"));
    puts("PASS directory rename, delete, nonempty/cycle/collision protection");

    CHECK(!nk_create(v, "/", "replacement.txt"));
    CHECK(nk_write(v, "/replacement.txt", 0, 3, "new") == 3);
    char recovery[4096];
    nk_test_fail_move_after_backup = 1;
    CHECK(nk_move(v, "/replacement.txt", "/", "hello.txt", 1, recovery, sizeof(recovery)) == -1);
    CHECK(errno == ENOSPC && !recovery[0]);
    verify(v, "/hello.txt", "Hello NTFS!\r\n", 13);
    verify(v, "/replacement.txt", "new", 3);
    puts("PASS failed replacement restores old destination and preserves source");
    CHECK(!nk_move(v, "/replacement.txt", "/", "hello.txt", 1, recovery, sizeof(recovery)));
    verify(v, "/hello.txt", "new", 3);
    CHECK(!nk_move(v, "/hello.txt", "/", "HELLO.TXT", 0, recovery, sizeof(recovery)));
    verify(v, "/HELLO.TXT", "new", 3);
    CHECK(nk_write(v, "/HELLO.TXT", 0, 13, "Hello NTFS!\r\n") == 13);
    puts("PASS replace existing file and case-only rename");

    CHECK(!nk_mkdir(v, "/", "unicode-rename"));
    CHECK(!nk_create(v, "/unicode-rename", "Δ.txt"));
    CHECK(!nk_lookup_name(v, "/unicode-rename", "δ.TXT", stored_name, sizeof(stored_name)));
    CHECK(!strcmp(stored_name, "Δ.txt"));
    CHECK(nk_write(v, "/unicode-rename/Δ.txt", 0, 3, "abc") == 3);
    nk_stat uppercase, lowercase;
    CHECK(!nk_stat_path(v, "/unicode-rename/Δ.txt", &uppercase));
    nk_test_fail_move_after_backup = 1;
    CHECK(nk_move(v, "/unicode-rename/Δ.TXT", "/unicode-rename", "δ.txt", 0,
                  recovery, sizeof(recovery)) == -1);
    CHECK(errno == ENOSPC && !recovery[0]);
    const char *original_names[] = {"Δ.txt"};
    struct expected_names original = {original_names, 1, 0, 0, v};
    CHECK(!nk_list(v, "/unicode-rename", exact_entry, &original) && original.seen == 1);
    verify(v, "/unicode-rename/Δ.txt", "abc", 3);
    puts("PASS failed case-only rename restores the original stored spelling");

    CHECK(!nk_move(v, "/unicode-rename/Δ.txt", "/unicode-rename", "δ.txt", 0,
                   recovery, sizeof(recovery)));
    const char *renamed_names[] = {"δ.txt"};
    struct expected_names unicode = {renamed_names, 1, 0, 0, v};
    CHECK(!nk_list(v, "/unicode-rename", exact_entry, &unicode) && unicode.seen == 1);
    CHECK(!nk_stat_path(v, "/unicode-rename/δ.txt", &lowercase));
    CHECK(!nk_lookup_name(v, "/unicode-rename", "Δ.TXT", stored_name, sizeof(stored_name)));
    CHECK(!strcmp(stored_name, "δ.txt"));
    CHECK(uppercase.inode == lowercase.inode);
    verify(v, "/unicode-rename/δ.txt", "abc", 3);
    puts("PASS case-only Unicode rename keeps the inode and stores the requested spelling");

    CHECK(!nk_create(v, "/", "fill.bin"));
    long long filled = 0;
    int reached_full = 0;
    while (filled < capacity * 2) {
        long long written = nk_write(v, "/fill.bin", filled, large_size, large);
        if (written < 0) {
            CHECK(errno == ENOSPC);
            reached_full = 1;
            break;
        }
        CHECK(written > 0 && written <= (long long)large_size);
        filled += written;
    }
    CHECK(reached_full);
    verify(v, "/HELLO.TXT", "Hello NTFS!\r\n", 13);
    CHECK(!nk_delete(v, "/fill.bin"));
    CHECK(!nk_create(v, "/", "after-full.txt"));
    CHECK(nk_write(v, "/after-full.txt", 0, 2, "OK") == 2);
    puts("PASS disk full reports ENOSPC, existing content intact, free space reusable");

    unsigned barriers = im.flushes;
    im.fail_flush = 1;
    CHECK(nk_sync(v) == -1 && im.flushes == barriers + 1);
    im.fail_flush = 0;
    CHECK(!nk_sync(v) && im.flushes == barriers + 2);
    CHECK(!nk_sync(v) && im.flushes == barriers + 3);
    puts("PASS exactly one backing flush per explicit sync, including clean and retry");
    puts("PASS flush failure is reported, subsequent flush succeeds");

    // A failed block write must not become a positive byte count in the facade.
    im.fail_writes = 1;
    CHECK(nk_write(v, "/HELLO.TXT", 0, 13, "XXXXXXXXXXXXX") == -1);
    im.fail_writes = 0;
    // An I/O failure is not an atomic-write promise: explicitly restore fixture.
    CHECK(nk_write(v, "/HELLO.TXT", 0, 13, "Hello NTFS!\r\n") == 13);
    puts("PASS device write failure propagates to caller");

    // Force an index root to grow into allocation-backed directory index blocks.
    CHECK(!nk_mkdir(v, "/", "many"));
    for (int i = 0; i < 200; i++) {
        char name[32]; snprintf(name, sizeof(name), "Entry-%03d.TxT", i);
        CHECK(!nk_create(v, "/many", name));
    }
    unsigned count = 0;
    CHECK(!nk_list(v, "/many", count_entry, &count) && count == 200);
    verify_directory_read_cost(v, &im);
    verify_pages(v);
    struct page_entries page = {.limit = 7};
    unsigned cookie_reads = im.reads;
    CHECK(nk_list_from(v, "/many", UINT64_MAX, page_entry, &page) == -1 && errno == EINVAL);
    CHECK(im.reads == cookie_reads);
    unsigned before_bad_read = im.writes;
    im.fail_reads = 1;
    CHECK(nk_list_from(v, "/many", 0, page_entry, &page) == -1 && errno == EIO);
    im.fail_reads = 0;
    CHECK(im.writes == before_bad_read);
    verify_pages(v);
    puts("PASS directory pagination: native cookies, 1/2/7/13/31-entry pages, 200 unique names, EOF, invalid-cookie and read-error refusal");
    CHECK(!nk_sync(v) && im.flushes > 0);
    CHECK(!nk_umount(v));
    puts("PASS directory index growth (200 files), flush and close");

    io.readonly = 1;
    unsigned before = im.writes;
    v = mount_image(&io);
    verify(v, "/hello.txt", "Hello NTFS!\r\n", 13);
    verify_case_listing(v);
    verify(v, "/Moved/données.txt", "Unicode", 7);
    verify(v, "/large.bin", extended, sizeof(extended));
    count = 0;
    CHECK(!nk_list(v, "/many", count_entry, &count) && count == 200);
    verify_pages(v);
    CHECK(nk_write(v, "/hello.txt", 0, 1, "X") == -1 && errno == EROFS);
    CHECK(nk_create(v, "/", "forbidden") == -1 && errno == EROFS);
    CHECK(!nk_readlink(v, "/relative-link", link_result, sizeof(link_result)) && !strcmp(link_result, link_target));
    CHECK(nk_symlink(v, "/", "readonly-link", "hello.txt") == -1 && errno == EROFS);
    verify(v, "/aliases/copy.txt", "link", 4);
    CHECK(!nk_stat_path(v, "/aliases/copy.txt", &hardlink_alias));
    CHECK(hardlink_alias.reference == hardlink_source.reference && hardlink_alias.link_count == 1);
    CHECK(!nk_publication_claim(v, "/aliases/copy.txt", hardlink_alias.reference,
          NK_CLAIM_READ, claim_readback, sizeof(claim_readback)));
    CHECK(!memcmp(claim, claim_readback, sizeof(claim)));
    CHECK(nk_publication_claim(v, "/aliases/copy.txt", hardlink_alias.reference,
          NK_CLAIM_DELETE, NULL, 0) == -1 && errno == EROFS);
    CHECK(nk_hardlink(v, "/aliases/copy.txt", hardlink_alias.reference, "/", "readonly-alias") == -1 &&
          errno == EROFS);
    CHECK(nk_delete(v, "/hello.txt") == -1 && errno == EROFS);
    CHECK(!nk_stat_path(v, "/timestamps.txt", &dated));
    CHECK(dated.mtime == 1500000001 && dated.mtime_nsec == 456789100);
    CHECK(dated.btime == 1234567890 && dated.btime_nsec == 234567800);
    CHECK(!nk_stat_path(v, "/pre-1970.txt", &dated));
    CHECK(dated.btime == -1 && dated.btime_nsec == 234567800);
    CHECK(nk_set_times(v, "/timestamps.txt", &dates) == -1 && errno == EROFS);
    CHECK(!nk_umount(v));
    CHECK(before == im.writes);
    puts("PASS persistence after reopen, readonly causes zero writes");

    io.readonly = 0;
    v = mount_image(&io);
    if (argc == 4) {
        CHECK(!nk_umount(v));
        CHECK(!close(im.fd));
        free(large);
        printf("CLEAN_IMAGE %s\n", argv[1]);
        return 0;
    }
    CHECK(!nk_create(v, "/", "hiberfil.sys"));
    unsigned char hiber[4096] = {'h','i','b','r'};
    CHECK(nk_write(v, "/hiberfil.sys", 0, sizeof(hiber), hiber) == sizeof(hiber));
    CHECK(!nk_umount(v));
    before = im.writes;
    char error[512] = {0};
    CHECK(nk_mount_io(&io, error, sizeof(error)) == NULL);
    CHECK(before == im.writes);
    puts("PASS hibernation blocks write mount before any device write");
    // Keep this fixture: independent OS/Windows verification can read it.
    CHECK(!close(im.fd));
    free(large);
    printf("IMAGE %s\n", argv[1]);
    return 0;
}
