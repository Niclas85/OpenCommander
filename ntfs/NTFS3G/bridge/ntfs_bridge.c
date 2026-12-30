// Adapted for OpenCommander from whereteam/ntfskit b7153a8dd51b895d0a87345c6ad8e95bda963ed3.
// See ../THIRD-PARTY.md. Only the byte-copy engine facade is included.
/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "ntfs_bridge.h"

#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <errno.h>
#include <time.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <limits.h>
#include <CoreFoundation/CoreFoundation.h>
#ifdef NK_TESTING
int nk_test_fail_move_after_backup;
#endif

#include <ntfs-3g/types.h>
#include <ntfs-3g/layout.h>
#include <ntfs-3g/volume.h>
#include <ntfs-3g/inode.h>
#include <ntfs-3g/dir.h>
#include <ntfs-3g/attrib.h>
#include <ntfs-3g/unistr.h>
#include <ntfs-3g/ntfstime.h>
#include <ntfs-3g/device.h>
#include <ntfs-3g/reparse.h>
#include <ntfs-3g/runlist.h>
#include <ntfs-3g/logfile.h>

struct nk_volume {
    ntfs_volume *vol;
    void *devctx;
};

/* ---- callback-backed ntfs_device ---- */

struct nk_devctx {
    nk_io io;
    s64   pos;
};

static int nkdev_open(struct ntfs_device *dev, int flags) {
    if ((flags & O_ACCMODE) == O_RDONLY)
        NDevSetReadOnly(dev);
    NDevSetOpen(dev);
    return 0;
}

static int nkdev_close(struct ntfs_device *dev) {
    NDevClearOpen(dev);
    return 0;
}

static s64 nkdev_seek(struct ntfs_device *dev, s64 offset, int whence) {
    struct nk_devctx *c = dev->d_private;
    if (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END) {
        errno = EINVAL; return -1;
    }
    s64 base = whence == SEEK_SET ? 0 :
               whence == SEEK_CUR ? c->pos : c->io.size;
    if (offset < -base || offset > c->io.size - base) { errno = EINVAL; return -1; }
    c->pos = base + offset;
    return c->pos;
}

static s64 nkdev_pread(struct ntfs_device *dev, void *buf, s64 count, s64 offset) {
    struct nk_devctx *c = dev->d_private;
    if (count < 0 || offset < 0 || offset > c->io.size || count > c->io.size - offset) {
        errno = EINVAL; return -1;
    }
    if (!count) return 0;
    s64 n = c->io.pread(c->io.ctx, buf, count, offset);
    if (n < 0) { errno = EIO; return -1; }
    return n;
}

static s64 nkdev_pwrite(struct ntfs_device *dev, const void *buf, s64 count, s64 offset) {
    struct nk_devctx *c = dev->d_private;
    if (NDevReadOnly(dev) || c->io.readonly) { errno = EROFS; return -1; }
    if (count < 0 || offset < 0 || offset > c->io.size || count > c->io.size - offset) {
        errno = EINVAL; return -1;
    }
    if (!count) return 0;
    s64 n = c->io.pwrite(c->io.ctx, buf, count, offset);
    if (n < 0) { errno = EIO; return -1; }
    NDevSetDirty(dev);
    return n;
}

static s64 nkdev_read(struct ntfs_device *dev, void *buf, s64 count) {
    struct nk_devctx *c = dev->d_private;
    s64 n = nkdev_pread(dev, buf, count, c->pos);
    if (n > 0) c->pos += n;
    return n;
}

static s64 nkdev_write(struct ntfs_device *dev, const void *buf, s64 count) {
    struct nk_devctx *c = dev->d_private;
    s64 n = nkdev_pwrite(dev, buf, count, c->pos);
    if (n > 0) c->pos += n;
    return n;
}

static int nkdev_sync(struct ntfs_device *dev) {
    struct nk_devctx *c = dev->d_private;
    if (!c->io.readonly && c->io.sync(c->io.ctx)) { errno = EIO; return -1; }
    NDevClearDirty(dev);
    return 0;
}

static int nkdev_stat(struct ntfs_device *dev, struct stat *buf) {
    struct nk_devctx *c = dev->d_private;
    memset(buf, 0, sizeof(*buf));
    buf->st_mode = S_IFREG | 0600;   /* image-file semantics: no ioctls */
    buf->st_size = c->io.size;
    return 0;
}

static int nkdev_ioctl(struct ntfs_device *dev, unsigned long request, void *argp) {
    (void)dev; (void)request; (void)argp;
    errno = ENOTSUP;
    return -1;
}

static struct ntfs_device_operations nk_dev_ops = {
    .open   = nkdev_open,
    .close  = nkdev_close,
    .seek   = nkdev_seek,
    .read   = nkdev_read,
    .write  = nkdev_write,
    .pread  = nkdev_pread,
    .pwrite = nkdev_pwrite,
    .sync   = nkdev_sync,
    .stat   = nkdev_stat,
    .ioctl  = nkdev_ioctl,
};

static nk_volume *mount_once(const nk_io *io, char *errbuf, size_t errlen) {
    struct nk_devctx *c = calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->io = *io;

    struct ntfs_device *dev = ntfs_device_alloc("fskit-block", 0, &nk_dev_ops, c);
    if (!dev) { free(c); return NULL; }

    // No recovery/hibernation override: never reset the Windows journal here.
    ntfs_mount_flags flags = io->readonly ? NTFS_MNT_RDONLY : NTFS_MNT_NONE;
    ntfs_volume *vol = ntfs_device_mount(dev, flags);
    if (!vol) {
        if (errbuf && errlen)
            snprintf(errbuf, errlen, "ntfs_device_mount: %s", strerror(errno));
        ntfs_device_free(dev);
        free(c);
        return NULL;
    }
    nk_volume *v = calloc(1, sizeof(*v));
    if (!v) { ntfs_umount(vol, TRUE); free(c); return NULL; }
    v->vol = vol;
    v->devctx = c;
    if (ntfs_set_ignore_case(vol)) { nk_umount(v); return NULL; }
    return v;
}

static void safety_message(const nk_safety_report *report, char *buffer, size_t length) {
    if (!buffer || !length) return;
    const char *reason = "Write refused: NTFS safety inspection failed";
    if (report->blockers & NK_BLOCK_IO)
        reason = "Write refused: NTFS metadata could not be read or closed reliably";
    else if (report->blockers & NK_BLOCK_JOURNAL_INVALID)
        reason = "Write refused: NTFS journal is invalid or unreadable; repair is required";
    else if (report->blockers & NK_BLOCK_WINDOWS_CACHE)
        reason = "Write refused: Windows cached metadata/fast restart must be resolved on Windows";
    else if (report->blockers & NK_BLOCK_HIBERNATED)
        reason = "Write refused: Windows is hibernated; resume and shut down Windows fully";
    else if (report->blockers & NK_BLOCK_VERSION)
        reason = "Write refused: this NTFS version is not supported for writing";
    else if (report->blockers & NK_BLOCK_REPLAY_REQUIRED)
        reason = "Write refused: NTFS journal replay is required; no journal was cleared or replayed";
    else if (report->blockers & NK_BLOCK_DIRTY)
        reason = "Write refused: NTFS is marked dirty and requires a filesystem check";
    snprintf(buffer, length, "%s", reason);
}

int nk_inspect_io(const nk_io *io, nk_safety_report *report, char *errbuf, size_t errlen) {
    if (errbuf && errlen) errbuf[0] = '\0';
    if (report) memset(report, 0, sizeof(*report));
    if (!io || !report || !io->pread || io->size < 512) {
        if (report) { report->blockers = NK_BLOCK_IO; report->error_code = EINVAL; }
        errno = EINVAL; return -1;
    }
    if (ntfs_set_char_encoding("UTF-8")) {
        report->blockers = NK_BLOCK_IO; report->error_code = errno ? errno : EIO;
        safety_message(report, errbuf, errlen); return -1;
    }
    nk_io check = *io;
    check.readonly = 1;
    check.pwrite = NULL;
    check.sync = NULL;
    nk_volume *probe = mount_once(&check, errbuf, errlen);
    if (!probe) {
        report->blockers = NK_BLOCK_IO; report->error_code = errno ? errno : EIO;
        errno = report->error_code; return -1;
    }
    report->major_version = probe->vol->major_ver;
    report->minor_version = probe->vol->minor_ver;
    report->volume_flags = le16_to_cpu(probe->vol->flags);
    if (report->major_version != 3 || report->minor_version != 1) report->blockers |= NK_BLOCK_VERSION;
    if (probe->vol->flags & VOLUME_IS_DIRTY) report->blockers |= NK_BLOCK_DIRTY;
    errno = 0;
    if (ntfs_volume_check_hiberfile(probe->vol, 0)) {
        report->hibernation_state = errno == EPERM ? 1 : 2;
        report->blockers |= errno == EPERM ? NK_BLOCK_HIBERNATED : NK_BLOCK_IO;
        report->error_code = errno ? errno : EIO;
    }

    ntfs_inode *inode = ntfs_inode_open(probe->vol, FILE_LogFile);
    ntfs_attr *attribute = inode ? ntfs_attr_open(inode, AT_DATA, AT_UNNAMED, 0) : NULL;
    RESTART_PAGE_HEADER *restart = NULL;
    if (!attribute || !ntfs_check_logfile(attribute, &restart)) {
        report->journal_state = NK_JOURNAL_INVALID;
        report->blockers |= NK_BLOCK_JOURNAL_INVALID;
    } else if (restart && restart->major_ver == const_cpu_to_sle16(2) &&
               restart->minor_ver == const_cpu_to_sle16(0)) {
        // Match NTFS-3G's additional cache/fast-restart guard, even if the
        // restart area's clean bit is set. Never drop cached Windows metadata.
        report->journal_state = NK_JOURNAL_WINDOWS_CACHE;
        report->blockers |= NK_BLOCK_WINDOWS_CACHE;
    } else if (!ntfs_is_logfile_clean(attribute, restart)) {
        report->journal_state = NK_JOURNAL_REPLAY_REQUIRED;
        report->blockers |= NK_BLOCK_REPLAY_REQUIRED;
    } else {
        report->journal_state = NK_JOURNAL_CLEAN;
    }
    free(restart);
    if (attribute) ntfs_attr_close(attribute);
    if (inode && ntfs_inode_close(inode)) {
        report->blockers |= NK_BLOCK_IO;
        report->error_code = errno ? errno : EIO;
    }
    if (nk_umount(probe)) {
        report->blockers |= NK_BLOCK_IO;
        report->error_code = errno ? errno : EIO;
    }
    if (report->blockers) safety_message(report, errbuf, errlen);
    if (report->blockers & NK_BLOCK_IO) { errno = report->error_code; return -1; }
    return 0;
}

nk_volume *nk_mount_io(const nk_io *io, char *errbuf, size_t errlen) {
    if (errbuf && errlen) errbuf[0] = '\0';
    if (!io || !io->pread || io->size < 512 ||
        (!io->readonly && (!io->pwrite || !io->sync))) {
        errno = EINVAL; return NULL;
    }
    if (ntfs_set_char_encoding("UTF-8")) return NULL;
    if (!io->readonly) {
        nk_safety_report report;
        if (nk_inspect_io(io, &report, errbuf, errlen)) return NULL;
        if (report.blockers) {
            errno = EROFS; return NULL;
        }
    }
    return mount_once(io, errbuf, errlen);
}

static int writable(nk_volume *v) {
    if (!v) { errno = EINVAL; return 0; }
    if (NVolReadOnly(v->vol)) { errno = EROFS; return 0; }
    return 1;
}

static int valid_name(const char *name) {
    if (!name || !*name || !strcmp(name, ".") || !strcmp(name, "..") ||
        strpbrk(name, "/\\:*?\"<>|") || strlen(name) > 1020) {
        errno = EINVAL; return 0;
    }
    size_t len = strlen(name);
    if (name[len - 1] == '.' || name[len - 1] == ' ') { errno = EINVAL; return 0; }
    for (const unsigned char *p = (const unsigned char *)name; *p; p++) {
        if (*p < 32) { errno = EINVAL; return 0; }
    }
    return 1;
}

int nk_umount(nk_volume *v) {
    if (!v) { errno = EINVAL; return -1; }
    int r = ntfs_umount(v->vol, FALSE);
    free(v->devctx);
    free(v);
    return r;
}

int nk_statvfs(nk_volume *v, long long *total_bytes, long long *free_bytes,
               int *cluster_size) {
    if (!v) return -1;
    ntfs_volume *vol = v->vol;
    // The engine maintains these counts during allocation/free. Re-scanning
    // the entire $Bitmap for every statfs call stalls multi-terabyte FSKit
    // volumes and serializes unrelated directory and file operations behind it.
    if (!NVolFreeSpaceKnown(vol) && ntfs_volume_get_free_space(vol) < 0) return -1;
    if (total_bytes)  *total_bytes  = (long long)vol->nr_clusters * vol->cluster_size;
    if (free_bytes)   *free_bytes   = (long long)vol->free_clusters * vol->cluster_size;
    if (cluster_size) *cluster_size = (int)vol->cluster_size;
    return 0;
}
#ifdef NK_TESTING
long long nk_test_recount_free(nk_volume *v) {
    if (ntfs_volume_get_free_space(v->vol)) return -1;
    return (long long)v->vol->free_clusters * v->vol->cluster_size;
}
#endif

int nk_label(nk_volume *v, char *buf, size_t buflen) {
    if (!v || !buf || buflen == 0) return -1;
    const char *name = v->vol->vol_name;
    snprintf(buf, buflen, "%s", name ? name : "");
    return 0;
}

/* Interix-style symlink: SYSTEM file whose data starts with "IntxLNK\1"
 * (the format ntfs_create_symlink writes, same as ntfs-3g's FUSE driver). */
static int is_intx_symlink(ntfs_attr *na) {
    if (!na || na->data_size < 10 || na->data_size > 4096 + 8) return 0;
    le64 magic = 0;
    if (ntfs_attr_pread(na, 0, sizeof(magic), &magic) != sizeof(magic)) return 0;
    return magic == INTX_SYMBOLIC_LINK;
}

static int read_intx_target(ntfs_attr *na, char *target, size_t capacity) {
    const s64 length = na->data_size - (s64)sizeof(le64);
    ntfschar units[PATH_MAX];
    if (length <= 0 || length % sizeof(ntfschar)) { errno = EILSEQ; return -1; }
    if (length >= (s64)sizeof(units)) { errno = ENAMETOOLONG; return -1; }
    if (ntfs_attr_pread(na, sizeof(le64), length, units) != length) { errno = EIO; return -1; }
    for (size_t i = 0; i < (size_t)length / sizeof(ntfschar); ++i) {
        if (!units[i]) { errno = EILSEQ; return -1; }
    }
    CFStringRef text = CFStringCreateWithBytes(kCFAllocatorDefault, (const UInt8 *)units,
                                              length, kCFStringEncodingUTF16LE, false);
    if (!text) { errno = EILSEQ; return -1; }
    const CFRange range = CFRangeMake(0, CFStringGetLength(text));
    CFIndex bytes = 0;
    const CFIndex converted = CFStringGetBytes(text, range, kCFStringEncodingUTF8,
                                              0, false, NULL, 0, &bytes);
    int result = 0;
    if (converted != range.length || bytes <= 0) { errno = EILSEQ; result = -1; }
    else if ((size_t)bytes >= capacity || bytes >= PATH_MAX) { errno = ENAMETOOLONG; result = -1; }
    else if (!CFStringGetCString(text, target, bytes + 1, kCFStringEncodingUTF8)) {
        errno = EILSEQ; result = -1;
    }
    CFRelease(text);
    return result;
}

int nk_readlink(nk_volume *v, const char *path, char *target, size_t capacity) {
    if (!v || !path || !target || !capacity) { errno = EINVAL; return -1; }
    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, path);
    if (!ni) return -1;
    ntfs_attr *na = NULL;
    int result = -1;
    if (ni->flags & FILE_ATTR_REPARSE_POINT) errno = ENOTSUP;
    else if (!(ni->flags & FILE_ATTR_SYSTEM)) errno = EINVAL;
    else {
        na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
        if (na) {
            if (is_intx_symlink(na)) result = read_intx_target(na, target, capacity);
            else errno = EINVAL;
        }
    }
    int saved = result ? (errno ? errno : EIO) : 0;
    if (na) ntfs_attr_close(na);
    if (ntfs_inode_close(ni) && !saved) saved = errno ? errno : EIO;
    if (saved) { errno = saved; return -1; }
    return 0;
}

static void unpack_time(ntfs_time value, long long *seconds, int32_t *nanoseconds) {
    /* Floor, rather than truncate, fractional pre-1970 dates. Wide arithmetic
     * also avoids signed overflow when subtracting the NTFS epoch offset. */
    __int128 ticks = (__int128)sle64_to_cpu(value) - NTFS_TIME_OFFSET;
    __int128 sec = ticks / 10000000;
    __int128 remainder = ticks % 10000000;
    if (remainder < 0) { sec--; remainder += 10000000; }
    *seconds = (long long)sec;
    *nanoseconds = (int32_t)(remainder * 100);
}

static uint64_t inode_reference(ntfs_inode *inode) {
    return MK_MREF(inode->mft_no, le16_to_cpu(inode->mrec->sequence_number));
}

static uint32_t logical_link_count(ntfs_inode *inode) {
    const uint32_t raw = le16_to_cpu(inode->mrec->link_count);
    if (raw <= 1 || (inode->mrec->flags & MFT_RECORD_IS_DIRECTORY)) return raw;

    ntfs_attr_search_ctx *ctx = ntfs_attr_get_search_ctx(inode, NULL);
    if (!ctx) return raw;
    uint32_t count = 0;
    while (!ntfs_attr_lookup(AT_FILE_NAME, AT_UNNAMED, 0, CASE_SENSITIVE, 0, NULL, 0, ctx)) {
        ATTR_RECORD *attr = ctx->attr;
        const uint32_t length = le32_to_cpu(attr->length);
        const uint32_t offset = le16_to_cpu(attr->value_offset);
        const uint32_t value_length = le32_to_cpu(attr->value_length);
        if (attr->non_resident || offset > length ||
            value_length > length - offset ||
            value_length < offsetof(FILE_NAME_ATTR, file_name)) {
            count = raw;
            break;
        }
        const FILE_NAME_ATTR *name = (const FILE_NAME_ATTR *)((const char *)attr + offset);
        if (name->file_name_type != FILE_NAME_DOS) ++count;
    }
    if (errno != ENOENT || !count || count > raw) count = raw;
    ntfs_attr_put_search_ctx(ctx);
    return count;
}

static void fill_stat(ntfs_inode *ni, ntfs_attr *na, nk_stat *st) {
    memset(st, 0, sizeof(*st));
    st->is_dir = (ni->mrec->flags & MFT_RECORD_IS_DIRECTORY) ? 1 : 0;
    st->inode = (uint64_t)ni->mft_no;
    st->reference = inode_reference(ni);
    st->link_count = logical_link_count(ni);
    st->is_symlink = (ni->flags & FILE_ATTR_REPARSE_POINT) ? 1 : 0;
    const int intx = !st->is_symlink && (ni->flags & FILE_ATTR_SYSTEM) && is_intx_symlink(na);
    if (intx) st->is_symlink = 1;
    if (na) {
        st->size = (long long)na->data_size;
        st->alloc_size = (long long)na->allocated_size;
        if (intx) {
            char target[PATH_MAX];
            if (!read_intx_target(na, target, sizeof(target))) st->size = (long long)strlen(target);
        }
        st->is_resident = NAttrNonResident(na) ? 0 : 1;
        /* Compressed/encrypted data can't be mapped for the kernel — those go
         * through the byte-copy path. Resident files convert to non-resident
         * in nk_blockmap; sparse holes pack as zero-fill extents. */
        st->koio_ok = !(na->data_flags & (ATTR_IS_COMPRESSED | ATTR_IS_ENCRYPTED)) &&
                      !st->is_symlink;
    }
    unpack_time(ni->last_access_time, &st->atime, &st->atime_nsec);
    unpack_time(ni->last_data_change_time, &st->mtime, &st->mtime_nsec);
    unpack_time(ni->last_mft_change_time, &st->ctime, &st->ctime_nsec);
    unpack_time(ni->creation_time, &st->btime, &st->btime_nsec);
}

int nk_stat_path(nk_volume *v, const char *path, nk_stat *st) {
    if (!v || !path || !st) { errno = EINVAL; return -1; }
    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, path);
    if (!ni) return -1;
    ntfs_attr *na = NULL;
    if (!(ni->mrec->flags & MFT_RECORD_IS_DIRECTORY)) {
        na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
        if (!na) {
            int saved = errno;
            ntfs_inode_close(ni); errno = saved; return -1;
        }
    }
    fill_stat(ni, na, st);
    if (na) ntfs_attr_close(na);
    return ntfs_inode_close(ni);
}

int nk_lookup_name(nk_volume *v, const char *directory, const char *name,
                   char *stored_name, size_t capacity) {
    if (!v || !directory || !name || !*name || strchr(name, '/') || !stored_name || !capacity) {
        errno = EINVAL;
        return -1;
    }
    ntfschar *requested = NULL;
    int requested_length = ntfs_mbstoucs(name, &requested);
    if (requested_length < 0) return -1;
    ntfs_inode *parent = ntfs_pathname_to_inode(v->vol, NULL, directory);
    if (!parent) {
        free(requested);
        return -1;
    }
    MFT_REF reference = ntfs_inode_lookup_by_name(parent, requested, requested_length);
    int saved = reference == (MFT_REF)-1 ? (errno ? errno : EIO) : 0;
    u64 parent_number = parent->mft_no;
    if (ntfs_inode_close(parent) && !saved) saved = errno ? errno : EIO;
    ntfs_inode *inode = saved ? NULL : ntfs_inode_open(v->vol, reference);
    if (!inode && !saved) saved = errno ? errno : EIO;
    ntfs_attr_search_ctx *search = inode ? ntfs_attr_get_search_ctx(inode, NULL) : NULL;
    if (!search && !saved) saved = errno ? errno : EIO;
    ntfschar matched[NTFS_MAX_NAME_LEN];
    int matched_length = 0;
    while (search) {
        if (ntfs_attr_lookup(AT_FILE_NAME, AT_UNNAMED, 0, CASE_SENSITIVE, 0, NULL, 0, search)) {
            if (errno != ENOENT || !matched_length) saved = errno != ENOENT && errno ? errno : EIO;
            break;
        }
        ATTR_RECORD *attribute = search->attr;
        size_t offset = le16_to_cpu(attribute->value_offset);
        size_t length = le32_to_cpu(attribute->value_length);
        size_t record_length = le32_to_cpu(attribute->length);
        size_t header_length = offsetof(FILE_NAME_ATTR, file_name);
        if (attribute->non_resident || offset > record_length ||
            length > record_length - offset || length < header_length) {
            saved = EIO;
            break;
        }
        const FILE_NAME_ATTR *entry = (const FILE_NAME_ATTR *)((const u8 *)attribute + offset);
        int entry_length = entry->file_name_length;
        if (!entry_length || (size_t)entry_length > (length - header_length) / sizeof(ntfschar)) {
            saved = EIO;
            break;
        }
        if (MREF_LE(entry->parent_directory) != parent_number) continue;
        ntfschar spelling[NTFS_MAX_NAME_LEN];
        memcpy(spelling, (const u8 *)entry + header_length, (size_t)entry_length * sizeof(*spelling));
        if (!ntfs_names_are_equal(spelling, entry_length, requested, requested_length, IGNORE_CASE,
                                  v->vol->upcase, v->vol->upcase_len)) continue;
        int exact = entry_length == requested_length &&
                    !memcmp(spelling, requested, (size_t)entry_length * sizeof(*spelling));
        if (!matched_length || exact) {
            memcpy(matched, spelling, (size_t)entry_length * sizeof(*matched));
            matched_length = entry_length;
        }
        if (exact) break;
    }
    if (search) ntfs_attr_put_search_ctx(search);
    if (inode && ntfs_inode_close(inode) && !saved) saved = errno ? errno : EIO;
    free(requested);
    if (!saved) {
        char *utf8 = NULL;
        int length = ntfs_ucstombs(matched, matched_length, &utf8, 0);
        if (length < 0 || !utf8) saved = errno ? errno : EILSEQ;
        else if ((size_t)length >= capacity) saved = ERANGE;
        else memcpy(stored_name, utf8, (size_t)length + 1);
        free(utf8);
    }
    if (!saved) return 0;
    errno = saved;
    return -1;
}

enum list_details { LIST_NAMES, LIST_SIZES, LIST_ATTRIBUTES };

struct list_ctx {
    nk_volume   *v;
    nk_dirent_cb cb;
    void        *ctx;
    enum list_details details;
    int          stop;
    int          error;
};

static int nk_filldir(void *ctx, const ntfschar *name, const int name_len,
                      const int name_type, const s64 pos, const MFT_REF mref,
                      const unsigned dt_type) {
    struct list_ctx *lc = ctx;
    if (lc->stop || lc->error) return 1;
    if (name_type == FILE_NAME_DOS) return 0;          /* skip 8.3 aliases */
    if (MREF(mref) < (u64)FILE_first_user) return 0;   /* skip $MFT & friends */

    char *utf8 = NULL;
    if (ntfs_ucstombs(name, name_len, &utf8, 0) < 0 || !utf8) {
        free(utf8); lc->error = errno ? errno : EILSEQ; return 1;
    }

    int is_dot = utf8[0] == '.' &&
                 (utf8[1] == '\0' || (utf8[1] == '.' && utf8[2] == '\0'));
    if (!is_dot) {
        if (pos < 0 || pos == LLONG_MAX) { free(utf8); lc->error = EOVERFLOW; return 1; }
        nk_dirent e = { .name = utf8, .is_dir = dt_type == NTFS_DT_DIR,
                        .is_symlink = dt_type == NTFS_DT_LNK, .size = 0, .inode = MREF(mref), .next_cookie = (uint64_t)pos + 1 };
        nk_stat attributes;
        if (lc->details == LIST_ATTRIBUTES || (lc->details == LIST_SIZES && !e.is_dir)) {
            ntfs_inode *ni = ntfs_inode_open(lc->v->vol, mref);
            if (ni) {
                int directory = (ni->mrec->flags & MFT_RECORD_IS_DIRECTORY) != 0;
                ntfs_attr *na = directory ? NULL : ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
                if (!directory && !na) lc->error = errno ? errno : EIO;
                else if (lc->details == LIST_ATTRIBUTES) {
                    fill_stat(ni, na, &attributes);
                    e.attributes = &attributes;
                    e.is_dir = attributes.is_dir;
                    e.is_symlink = attributes.is_symlink;
                    e.size = attributes.size;
                } else if (na) e.size = (long long)na->data_size;
                if (na) ntfs_attr_close(na);
                if (ntfs_inode_close(ni) && !lc->error) lc->error = errno ? errno : EIO;
            }
            else lc->error = errno ? errno : EIO;
        }
        if (!lc->error && lc->cb(lc->ctx, &e) != 0) lc->stop = 1;
    }
    free(utf8);
    return lc->stop || lc->error ? 1 : 0;
}

static int list_from(nk_volume *v, const char *dir_path, uint64_t cookie,
                     enum list_details details, nk_dirent_cb cb, void *ctx) {
    if (!v || !dir_path || !cb || cookie > LLONG_MAX) { errno = EINVAL; return -1; }
    ntfs_inode *dir = ntfs_pathname_to_inode(v->vol, NULL, dir_path);
    if (!dir) return -1;
    struct list_ctx lc = { v, cb, ctx, details, 0, 0 };
    s64 pos = (s64)cookie;
    int r = ntfs_readdir(dir, &pos, &lc, nk_filldir);
    int saved = lc.error ? lc.error : (r && !lc.stop ? (errno ? errno : EIO) : 0);
    int close_result = ntfs_inode_close(dir);
    if (close_result && !saved) saved = errno ? errno : EIO;
    if (saved) { errno = saved; return -1; }
    return 0;
}

int nk_list(nk_volume *v, const char *dir_path, nk_dirent_cb cb, void *ctx) {
    return nk_list_from(v, dir_path, 0, cb, ctx);
}

int nk_list_from(nk_volume *v, const char *dir_path, uint64_t cookie, nk_dirent_cb cb, void *ctx) {
    return list_from(v, dir_path, cookie, LIST_SIZES, cb, ctx);
}

int nk_list_directory_page(nk_volume *v, const char *dir_path, uint64_t cookie,
                           int include_attributes, nk_dirent_cb cb, void *ctx) {
    return list_from(v, dir_path, cookie, include_attributes ? LIST_ATTRIBUTES : LIST_NAMES, cb, ctx);
}

long long nk_read(nk_volume *v, const char *path, long long offset,
                  long long count, void *buf) {
    if (!v || !path || offset < 0 || count < 0 || count > LLONG_MAX - offset || (!buf && count)) {
        errno = EINVAL; return -1;
    }
    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, path);
    if (!ni) return -1;
    long long n = -1;
    ntfs_attr *na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
    if (na) {
        if ((ni->flags & FILE_ATTR_SYSTEM) && is_intx_symlink(na)) errno = EINVAL;
        else n = (long long)ntfs_attr_pread(na, offset, count, buf);
        ntfs_attr_close(na);
    }
    int saved = n < 0 ? (errno ? errno : EIO) : 0;
    if (ntfs_inode_close(ni) && !saved) saved = errno ? errno : EIO;
    if (saved) { errno = saved; return -1; }
    return n;
}

long long nk_write(nk_volume *v, const char *path, long long offset,
                   long long count, const void *buf) {
    if (!writable(v)) return -1;
    if (offset < 0 || count < 0 || count > LLONG_MAX - offset || (!buf && count)) {
        errno = EINVAL; return -1;
    }
    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, path);
    if (!ni) return -1;
    if (ni->mft_no < FILE_first_user || (ni->flags & FILE_ATTR_REPARSE_POINT)) {
        ntfs_inode_close(ni); errno = EPERM; return -1;
    }
    long long n = -1;
    ntfs_attr *na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
    if (na) {
        if ((na->data_flags & (ATTR_IS_COMPRESSED | ATTR_IS_ENCRYPTED)) ||
            ((ni->flags & FILE_ATTR_SYSTEM) && is_intx_symlink(na))) {
            ntfs_attr_close(na); ntfs_inode_close(ni); errno = ENOTSUP; return -1;
        }
        n = (long long)ntfs_attr_pwrite(na, offset, count, buf);
    }
    /* Closing the attribute or inode can replace errno even on success. */
    int saved = n < 0 ? (errno ? errno : EIO) : 0;
    if (na) ntfs_attr_close(na);
    ntfs_inode_update_times(ni, NTFS_UPDATE_MCTIME);
    if (ntfs_inode_close(ni) && !saved) saved = errno ? errno : EIO;
    if (saved) { errno = saved; return -1; }
    return n;
}

static int create_node(nk_volume *v, const char *dir_path, const char *name,
                       mode_t type, const ntfschar *target, int target_len) {
    if (!writable(v) || !valid_name(name)) return -1;
    ntfs_inode *dir = ntfs_pathname_to_inode(v->vol, NULL, dir_path);
    if (!dir) return -1;
    ntfschar *ucs = NULL;
    int len = ntfs_mbstoucs(name, &ucs);
    /* NTFS names are at most 255 UCS-2 units; (u8) casts must never wrap. */
    if (len <= 0 || len > 255 || !ucs) { free(ucs); ntfs_inode_close(dir); errno = ENAMETOOLONG; return -1; }
    u64 existing = ntfs_inode_lookup_by_name(dir, ucs, len);
    if (existing != (u64)-1 || errno != ENOENT) {
        int saved = existing != (u64)-1 ? EEXIST : errno;
        free(ucs); ntfs_inode_close(dir); errno = saved; return -1;
    }
    ntfs_inode *ni = type == S_IFLNK
        ? ntfs_create_symlink(dir, const_cpu_to_le32(0), ucs, (u8)len, target, target_len)
        : ntfs_create(dir, const_cpu_to_le32(0), ucs, (u8)len, type);
    free(ucs);
    int r = ni ? 0 : -1;
    if (ni && ntfs_inode_close(ni)) r = -1;
    if (ntfs_inode_close(dir)) r = -1;
    return r;
}

int nk_create(nk_volume *v, const char *dir_path, const char *name) {
    return create_node(v, dir_path, name, S_IFREG, NULL, 0);
}

int nk_mkdir(nk_volume *v, const char *dir_path, const char *name) {
    return create_node(v, dir_path, name, S_IFDIR, NULL, 0);
}

int nk_symlink(nk_volume *v, const char *dir_path, const char *name, const char *target) {
    if (!writable(v)) return -1;
    if (!dir_path || !target || !*target) { errno = EINVAL; return -1; }
    const size_t length = strnlen(target, PATH_MAX);
    if (length == PATH_MAX) { errno = ENAMETOOLONG; return -1; }
    /* Filename helpers NFC/NFD-normalize on Darwin. A link target is data. */
    CFStringRef text = CFStringCreateWithBytes(kCFAllocatorDefault, (const UInt8 *)target,
                                              length, kCFStringEncodingUTF8, false);
    if (!text) { errno = EILSEQ; return -1; }
    ntfschar units[PATH_MAX];
    const CFRange range = CFRangeMake(0, CFStringGetLength(text));
    CFIndex bytes = 0;
    const CFIndex converted = CFStringGetBytes(text, range, kCFStringEncodingUTF16LE,
                                              0, false, (UInt8 *)units, sizeof(units), &bytes);
    CFRelease(text);
    if (converted != range.length || bytes <= 0 || bytes % sizeof(ntfschar)) { errno = EILSEQ; return -1; }
    return create_node(v, dir_path, name, S_IFLNK, units, (int)(bytes / sizeof(ntfschar)));
}

int nk_hardlink(nk_volume *v, const char *source, uint64_t expected_reference,
                const char *dir_path, const char *name) {
    if (!writable(v) || !valid_name(name)) return -1;
    if (!source || !dir_path || !expected_reference) { errno = EINVAL; return -1; }
    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, source);
    if (!ni) return -1;
    ntfs_inode *dir = NULL;
    ntfschar *ucs = NULL;
    int saved = 0;
    if (inode_reference(ni) != expected_reference) { saved = ESTALE; goto cleanup; }
    if (ni->mft_no < FILE_first_user || (ni->mrec->flags & MFT_RECORD_IS_DIRECTORY) ||
        (ni->flags & FILE_ATTR_REPARSE_POINT)) { saved = EPERM; goto cleanup; }
    /* Keep the link count within the Windows CreateHardLink limit. The
     * on-disk count also bounds names in namespaces with DOS aliases. */
    if (le16_to_cpu(ni->mrec->link_count) >= 1023) { saved = EMLINK; goto cleanup; }
    dir = ntfs_pathname_to_inode(v->vol, NULL, dir_path);
    if (!dir) { saved = errno ? errno : EIO; goto cleanup; }
    if (!(dir->mrec->flags & MFT_RECORD_IS_DIRECTORY)) { saved = ENOTDIR; goto cleanup; }
    if (dir->flags & FILE_ATTR_REPARSE_POINT) { saved = ENOTSUP; goto cleanup; }
    const int len = ntfs_mbstoucs(name, &ucs);
    if (len < 0) { saved = errno ? errno : EILSEQ; goto cleanup; }
    if (!len || len > 255 || !ucs) { saved = ENAMETOOLONG; goto cleanup; }
    const u64 existing = ntfs_inode_lookup_by_name(dir, ucs, len);
    if (existing != (u64)-1 || errno != ENOENT) {
        saved = existing != (u64)-1 ? EEXIST : (errno ? errno : EIO);
        goto cleanup;
    }
    if (ntfs_link(ni, dir, ucs, (u8)len)) saved = errno ? errno : EIO;
cleanup:
    free(ucs);
    if (dir && ntfs_inode_close(dir) && !saved) saved = errno ? errno : EIO;
    if (ntfs_inode_close(ni) && !saved) saved = errno ? errno : EIO;
    if (saved) { errno = saved; return -1; }
    return 0;
}

int nk_publication_claim(nk_volume *v, const char *path, uint64_t expected_reference,
                         int operation, void *bytes, size_t count) {
    if (!v || !path || !expected_reference || operation < NK_CLAIM_READ ||
        operation > NK_CLAIM_DELETE ||
        (operation != NK_CLAIM_DELETE && (!bytes || count != NK_PUBLICATION_CLAIM_SIZE))) {
        errno = EINVAL;
        return -1;
    }
    if (operation != NK_CLAIM_READ && !writable(v)) return -1;
    ntfs_inode *inode = ntfs_pathname_to_inode(v->vol, NULL, path);
    if (!inode) return -1;
    ntfschar *name = NULL;
    ntfs_attr *stream = NULL;
    int saved = 0;
    if (inode_reference(inode) != expected_reference) { saved = ESTALE; goto cleanup; }
    if (inode->mft_no < FILE_first_user || (inode->flags & FILE_ATTR_REPARSE_POINT) ||
        (inode->mrec->flags & MFT_RECORD_IS_DIRECTORY)) {
        saved = ENOTSUP;
        goto cleanup;
    }
    const int name_length = ntfs_mbstoucs("OpenCommander.PublicationClaim.v1", &name);
    if (name_length <= 0) { saved = errno ? errno : EIO; goto cleanup; }
    stream = ntfs_attr_open(inode, AT_DATA, name, (u32)name_length);
    if (!stream) {
        if (errno != ENOENT) { saved = errno ? errno : EIO; goto cleanup; }
        if (operation == NK_CLAIM_CREATE || operation == NK_CLAIM_SET) {
            if (ntfs_attr_add(inode, AT_DATA, name, (u8)name_length, bytes, (s64)count)) {
                saved = errno ? errno : EIO;
            }
        } else saved = ENOATTR;
        goto cleanup;
    }
    if (operation == NK_CLAIM_CREATE) { saved = EEXIST; goto cleanup; }
    if (stream->data_size != NK_PUBLICATION_CLAIM_SIZE ||
        (stream->data_flags & (ATTR_IS_COMPRESSED | ATTR_IS_ENCRYPTED))) {
        saved = EIO;
        goto cleanup;
    }
    s64 result;
    switch (operation) {
    case NK_CLAIM_READ:
        result = ntfs_attr_pread(stream, 0, (s64)count, bytes);
        break;
    case NK_CLAIM_DELETE:
        if (ntfs_attr_rm(stream)) saved = errno ? errno : EIO;
        goto cleanup;
    default:
        result = ntfs_attr_pwrite(stream, 0, (s64)count, bytes);
        break;
    }
    if (result != (s64)count) saved = result < 0 && errno ? errno : EIO;
cleanup:
    if (stream) ntfs_attr_close(stream);
    free(name);
    if (ntfs_inode_close(inode) && !saved) saved = errno ? errno : EIO;
    if (saved) { errno = saved; return -1; }
    return 0;
}

/* Split "/a/b/c" into parent "/a/b" (written into parent[]) and leaf "c". */
static const char *split_path(const char *path, char *parent, size_t plen_max) {
    const char *slash = strrchr(path, '/');
    if (!slash) return NULL;
    size_t plen = (size_t)(slash - path);
    if (plen == 0) { strcpy(parent, "/"); }
    else {
        if (plen >= plen_max) return NULL;
        memcpy(parent, path, plen);
        parent[plen] = '\0';
    }
    return slash + 1;
}

int nk_delete(nk_volume *v, const char *path) {
    if (!writable(v)) return -1;
    char parent[4096];
    const char *leaf = split_path(path, parent, sizeof(parent));
    if (!leaf) return -1;

    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, path);
    if (!ni) return -1;
    if (ni->mft_no < FILE_first_user) { ntfs_inode_close(ni); errno = EPERM; return -1; }
    ntfs_inode *dir = ntfs_pathname_to_inode(v->vol, NULL, parent);
    if (!dir) { ntfs_inode_close(ni); return -1; }

    ntfschar *ucs = NULL;
    int len = ntfs_mbstoucs(leaf, &ucs);
    if (len <= 0 || len > 255 || !ucs) {
        free(ucs); ntfs_inode_close(dir); ntfs_inode_close(ni); return -1;
    }

    /* ntfs_delete consumes (closes) both inodes, success or failure. */
    int r = ntfs_delete(v->vol, path, ni, dir, ucs, (u8)len);
    free(ucs);
    return r ? -1 : 0;
}

/* Rename the way ntfs-3g's FUSE front end does: link under the new name,
 * then delete the old name. Works for files and directories. */
int nk_rename(nk_volume *v, const char *old_path, const char *new_dir,
              const char *new_name) {
    if (!writable(v) || !valid_name(new_name)) return -1;
    // This primitive never replaces a destination. A transactional replacement
    // layer is required; deleting the destination first is not acceptable.
    char destination[4096];
    if (snprintf(destination, sizeof(destination), "%s/%s",
                 !strcmp(new_dir, "/") ? "" : new_dir, new_name) >= (int)sizeof(destination)) {
        errno = ENAMETOOLONG; return -1;
    }
    if (!strcmp(old_path, destination)) return 0;
    ntfs_inode *exists = ntfs_pathname_to_inode(v->vol, NULL, destination);
    if (exists) { ntfs_inode_close(exists); errno = EEXIST; return -1; }
    if (errno != ENOENT) return -1;

    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, old_path);
    if (!ni) return -1;
    if (ni->mft_no < FILE_first_user) { ntfs_inode_close(ni); errno = EPERM; return -1; }
    if ((ni->mrec->flags & MFT_RECORD_IS_DIRECTORY) &&
        !strncasecmp(destination, old_path, strlen(old_path)) && destination[strlen(old_path)] == '/') {
        ntfs_inode_close(ni); errno = EINVAL; return -1;
    }
    ntfs_inode *dir = ntfs_pathname_to_inode(v->vol, NULL, new_dir);
    if (!dir) { ntfs_inode_close(ni); return -1; }

    ntfschar *ucs = NULL;
    int len = ntfs_mbstoucs(new_name, &ucs);
    if (len <= 0 || len > 255 || !ucs) {
        free(ucs); ntfs_inode_close(dir); ntfs_inode_close(ni); return -1;
    }

    int r = ntfs_link(ni, dir, ucs, (u8)len);
    ntfs_inode_close(dir);
    ntfs_inode_close(ni);
    if (r) { free(ucs); return -1; }

    if (nk_delete(v, old_path) == 0) { free(ucs); return 0; }

    /* Deleting the old name failed — roll back the new link so the namespace
     * isn't left with two names for one file. */
    char ndir_buf[4096];
    snprintf(ndir_buf, sizeof(ndir_buf), "%s/%s",
             strcmp(new_dir, "/") == 0 ? "" : new_dir, new_name);
    ntfs_inode *nni = ntfs_pathname_to_inode(v->vol, NULL, ndir_buf);
    ntfs_inode *ndir = ntfs_pathname_to_inode(v->vol, NULL, new_dir);
    if (nni && ndir)
        ntfs_delete(v->vol, ndir_buf, nni, ndir, ucs, (u8)len);  /* consumes both */
    else {
        if (nni) ntfs_inode_close(nni);
        if (ndir) ntfs_inode_close(ndir);
    }
    free(ucs);
    return -1;
}

int nk_truncate(nk_volume *v, const char *path, long long size) {
    if (!writable(v)) return -1;
    if (size < 0) { errno = EINVAL; return -1; }
    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, path);
    if (!ni) return -1;
    if (ni->mft_no < FILE_first_user || (ni->flags & FILE_ATTR_REPARSE_POINT)) {
        ntfs_inode_close(ni); errno = EPERM; return -1;
    }
    int r = -1;
    ntfs_attr *na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
    if (na) {
        if ((na->data_flags & (ATTR_IS_COMPRESSED | ATTR_IS_ENCRYPTED)) ||
            ((ni->flags & FILE_ATTR_SYSTEM) && is_intx_symlink(na))) {
            ntfs_attr_close(na); ntfs_inode_close(ni); errno = ENOTSUP; return -1;
        }
        r = ntfs_attr_truncate(na, size);
        ntfs_attr_close(na);
    }
    ntfs_inode_update_times(ni, NTFS_UPDATE_MCTIME);
    if (ntfs_inode_close(ni)) r = -1;
    return r ? -1 : 0;
}

static int pack_time(nk_timestamp input, ntfs_time *output) {
    if (input.nanoseconds < 0 || input.nanoseconds >= 1000000000) {
        errno = EINVAL; return -1;
    }
    __int128 ticks = (__int128)input.seconds * 10000000 + NTFS_TIME_OFFSET + input.nanoseconds / 100;
    if (ticks < 0 || ticks > INT64_MAX) { errno = EOVERFLOW; return -1; }
    *output = cpu_to_sle64((int64_t)ticks);
    return 0;
}

int nk_validate_times(const nk_times *times) {
    if (!times || (times->valid & ~(NK_TIME_ACCESS | NK_TIME_MODIFY | NK_TIME_CHANGE | NK_TIME_BIRTH))) {
        errno = EINVAL; return -1;
    }
    ntfs_time unused;
    if (((times->valid & NK_TIME_ACCESS) && pack_time(times->access, &unused)) ||
        ((times->valid & NK_TIME_MODIFY) && pack_time(times->modify, &unused)) ||
        ((times->valid & NK_TIME_CHANGE) && pack_time(times->change, &unused)) ||
        ((times->valid & NK_TIME_BIRTH) && pack_time(times->birth, &unused))) return -1;
    return 0;
}

int nk_set_times(nk_volume *v, const char *path, const nk_times *times) {
    if (!v || !path) { errno = EINVAL; return -1; }
    if (nk_validate_times(times)) return -1;
    if (NVolReadOnly(v->vol)) { errno = EROFS; return -1; }
    ntfs_time access = 0, modify = 0, change = 0, birth = 0;
    if (((times->valid & NK_TIME_ACCESS) && pack_time(times->access, &access)) ||
        ((times->valid & NK_TIME_MODIFY) && pack_time(times->modify, &modify)) ||
        ((times->valid & NK_TIME_CHANGE) && pack_time(times->change, &change)) ||
        ((times->valid & NK_TIME_BIRTH) && pack_time(times->birth, &birth))) return -1;
    if (!times->valid) return 0;
    ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, path);
    if (!ni) return -1;
    if (ni->mft_no < FILE_first_user && ni->mft_no != FILE_root) {
        ntfs_inode_close(ni); errno = EPERM; return -1;
    }
    if (times->valid & NK_TIME_ACCESS) ni->last_access_time = access;
    if (times->valid & NK_TIME_MODIFY) ni->last_data_change_time = modify;
    if (times->valid & NK_TIME_BIRTH) ni->creation_time = birth;
    ni->last_mft_change_time = (times->valid & NK_TIME_CHANGE) ? change : ntfs_current_time();
    NInoFileNameSetDirty(ni);
    NInoSetDirty(ni);
    return ntfs_inode_close(ni);
}

int nk_sync(nk_volume *v) {
    if (!v) return -1;
    ntfs_inode *metadata[] = {v->vol->vol_ni, v->vol->lcnbmp_ni, v->vol->mft_ni, v->vol->mftmirr_ni};
    for (size_t i = 0; i < sizeof(metadata) / sizeof(metadata[0]); i++) {
        if (metadata[i] && ntfs_inode_sync(metadata[i])) return -1;
    }
    // An explicit FSKit barrier must reach the backing device even if
    // libntfs has already cleared its dirty bit. Flush once, after all inodes.
    return nkdev_sync(v->vol->dev);
}

static int is_case_only_path_change(nk_volume *v, const char *old_path, const char *destination) {
    ntfschar *old_name = NULL, *new_name = NULL;
    int old_length = ntfs_mbstoucs(old_path, &old_name);
    int new_length = old_length < 0 ? -1 : ntfs_mbstoucs(destination, &new_name);
    if (new_length < 0) {
        int saved = errno;
        free(old_name);
        free(new_name);
        errno = saved;
        return -1;
    }
    const ntfschar *upcase = v->vol->upcase;
    u32 upcase_length = v->vol->upcase_len;
    int different_spelling = !ntfs_names_are_equal(old_name, old_length, new_name, new_length,
                                                   CASE_SENSITIVE, upcase, upcase_length);
    int same_lookup = ntfs_names_are_equal(old_name, old_length, new_name, new_length,
                                           IGNORE_CASE, upcase, upcase_length);
    free(old_name);
    free(new_name);
    return different_spelling && same_lookup;
}

struct case_rename_lookup {
    ntfs_volume *volume;
    const ntfschar *requested;
    int requested_length;
    uint64_t inode;
    char *stored;
    int error;
};

static int find_case_rename_name(void *context, const ntfschar *name, const int length,
                                 const int type, const s64 position, const MFT_REF reference,
                                 const unsigned item_type) {
    (void)position;
    (void)item_type;
    struct case_rename_lookup *lookup = context;
    if (type == FILE_NAME_DOS || MREF(reference) != lookup->inode ||
        !ntfs_names_are_equal(name, length, lookup->requested, lookup->requested_length, IGNORE_CASE,
                              lookup->volume->upcase, lookup->volume->upcase_len))
        return 0;
    if (lookup->stored) lookup->error = EEXIST;
    else if (ntfs_ucstombs(name, length, &lookup->stored, 0) < 0 || !lookup->stored)
        lookup->error = errno ? errno : EILSEQ;
    return lookup->error != 0;
}

static char *stored_case_rename_name(nk_volume *v, const char *directory,
                                     const char *requested_name, uint64_t inode) {
    ntfs_inode *parent = ntfs_pathname_to_inode(v->vol, NULL, directory);
    if (!parent) return NULL;
    ntfschar *requested = NULL;
    int length = ntfs_mbstoucs(requested_name, &requested);
    struct case_rename_lookup lookup = {v->vol, requested, length, inode, NULL, 0};
    s64 cursor = 0;
    int result = length < 0 ? -1 : ntfs_readdir(parent, &cursor, &lookup, find_case_rename_name);
    int saved = lookup.error ? lookup.error : (result ? (errno ? errno : EIO) : 0);
    if (ntfs_inode_close(parent) && !saved) saved = errno ? errno : EIO;
    free(requested);
    if (saved || !lookup.stored) {
        free(lookup.stored);
        errno = saved ? saved : ENOENT;
        return NULL;
    }
    return lookup.stored;
}

int nk_move(nk_volume *v, const char *old_path, const char *new_dir,
            const char *new_name, int replace, char *recovery_path, size_t recovery_size) {
    if (!writable(v) || !valid_name(new_name)) return -1;
    if (!recovery_path || recovery_size < 4096) { errno = EINVAL; return -1; }
    recovery_path[0] = 0;
    char destination[4096], backup[4096], backup_name[80];
    int n = snprintf(destination, sizeof(destination), "%s/%s", !strcmp(new_dir, "/") ? "" : new_dir, new_name);
    if (n < 0 || n >= (int)sizeof(destination)) { errno = ENAMETOOLONG; return -1; }
    nk_stat source, target;
    if (nk_stat_path(v, old_path, &source)) return -1;
    if (nk_stat_path(v, destination, &target)) {
        if (errno != ENOENT) return -1;
        return nk_rename(v, old_path, new_dir, new_name);
    }
    if (!strcmp(old_path, destination)) return 0;
    if (source.inode == target.inode) {
        // Use the volume's lookup rules to distinguish a case change from
        // distinct hard links. Byte-wise case folding misses Unicode names.
        int case_only = is_case_only_path_change(v, old_path, destination);
        if (case_only <= 0) return case_only;
    } else {
        if (!replace) { errno = EEXIST; return -1; }
        if (source.is_dir != target.is_dir) { errno = source.is_dir ? ENOTDIR : EISDIR; return -1; }
        if (target.is_dir) {
            ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, destination);
            if (!ni) return -1;
            int r = ntfs_check_empty_dir(ni), saved = errno;
            ntfs_inode_close(ni);
            if (r) { errno = saved; return -1; }
        }
    }
    if (source.is_dir && !strncasecmp(destination, old_path, strlen(old_path)) &&
        destination[strlen(old_path)] == '/') { errno = EINVAL; return -1; }
    snprintf(backup_name, sizeof(backup_name), ".opencommander-recovery-%08x%08x", arc4random(), arc4random());
    n = snprintf(backup, sizeof(backup), "%s/%s", !strcmp(new_dir, "/") ? "" : new_dir, backup_name);
    if (n < 0 || n >= (int)sizeof(backup)) { errno = ENAMETOOLONG; return -1; }
    char *stored_name = NULL;
    if (source.inode == target.inode) {
        // The caller can use a case-insensitive alias for the source. Recover
        // the directory's actual spelling before changing either name.
        stored_name = stored_case_rename_name(v, new_dir, new_name, source.inode);
        if (!stored_name) return -1;
    }
    // Preserve the old destination under another name BEFORE replacing it.
    if (nk_rename(v, destination, new_dir, backup_name)) {
        int saved = errno;
        free(stored_name);
        errno = saved;
        return -1;
    }
    const char *move_source = source.inode == target.inode ? backup : old_path;
    int move_result;
    #ifdef NK_TESTING
    if (nk_test_fail_move_after_backup) {
        nk_test_fail_move_after_backup = 0;
        errno = ENOSPC;
        move_result = -1;
    } else
    #endif
    move_result = nk_rename(v, move_source, new_dir, new_name);
    if (move_result) {
        int saved = errno;
        int rollback = nk_rename(v, backup, new_dir, stored_name ? stored_name : new_name);
        free(stored_name);
        if (rollback) {
            snprintf(recovery_path, recovery_size, "%s", backup);
            errno = EIO;
        } else errno = saved;
        return -1;
    }
    free(stored_name);
    if (source.inode != target.inode && nk_delete(v, backup)) {
        snprintf(recovery_path, recovery_size, "%s", backup);
        return -1;
    }
    return 0;
}
