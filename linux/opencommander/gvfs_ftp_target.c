/* Private, size-limited write target for the local GVFS FTP copy job. */
#define FUSE_USE_VERSION 31
#include <errno.h>
#include <fcntl.h>
#include <fuse.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/prctl.h>
#include <string.h>
#include <unistd.h>

static off_t cap;
static int output;
static char name[256];
static off_t length;

static int named(const char *path)
{
    return name[0] && !strcmp(path, name);
}

static int valid_name(const char *path)
{
    return path[0] == '/' && path[1] && strlen(path) < sizeof name && !strchr(path + 1, '/');
}

static int info(const char *path, struct stat *st, struct fuse_file_info *file)
{
    (void)file;
    memset(st, 0, sizeof *st);
    st->st_uid = getuid();
    st->st_gid = getgid();
    if (!strcmp(path, "/")) {
        st->st_mode = S_IFDIR | 0700;
        st->st_nlink = 2;
        return 0;
    }
    if (!named(path))
        return -ENOENT;
    st->st_mode = S_IFREG | 0600;
    st->st_nlink = 1;
    st->st_size = length;
    return 0;
}

static int list(const char *path, void *buf, fuse_fill_dir_t fill, off_t offset,
                struct fuse_file_info *file, enum fuse_readdir_flags flags)
{
    (void)offset;
    (void)file;
    (void)flags;
    if (strcmp(path, "/"))
        return -ENOENT;
    fill(buf, ".", NULL, 0, 0);
    fill(buf, "..", NULL, 0, 0);
    if (name[0])
        fill(buf, name + 1, NULL, 0, 0);
    return 0;
}

static int create(const char *path, mode_t mode, struct fuse_file_info *file)
{
    (void)mode;
    (void)file;
    if (!valid_name(path))
        return -EINVAL;
    if (name[0])
        return -EEXIST;
    if (ftruncate(output, 0))
        return -errno;
    strcpy(name, path);
    length = 0;
    return 0;
}

static int open_file(const char *path, struct fuse_file_info *file)
{
    (void)file;
    return named(path) ? 0 : -ENOENT;
}

static int resize(const char *path, off_t size, struct fuse_file_info *file)
{
    (void)file;
    if (!named(path))
        return -ENOENT;
    if (size < 0 || size > cap)
        return -EFBIG;
    if (ftruncate(output, size))
        return -errno;
    length = size;
    return 0;
}

static int write_file(const char *path, const char *buf, size_t size, off_t offset, struct fuse_file_info *file)
{
    if (!named(path))
        return -ENOENT;
    if (file->flags & O_APPEND)
        offset = length;
    if (offset < 0 || offset > cap || size > (size_t)(cap - offset))
        return -EFBIG;
    ssize_t written = pwrite(output, buf, size, offset);
    if (written < 0)
        return -errno;
    if (offset + written > length)
        length = offset + written;
    return (int)written;
}

static int read_file(const char *path, char *buf, size_t size, off_t offset, struct fuse_file_info *file)
{
    (void)file;
    if (!named(path))
        return -ENOENT;
    ssize_t count = pread(output, buf, size, offset);
    return count < 0 ? -errno : (int)count;
}

static int unlink_file(const char *path)
{
    if (!named(path))
        return -ENOENT;
    if (ftruncate(output, 0))
        return -errno;
    name[0] = '\0';
    length = 0;
    return 0;
}

static int rename_file(const char *source, const char *target, unsigned flags)
{
    if (flags)
        return -EINVAL;
    if (!named(source))
        return -ENOENT;
    if (!valid_name(target))
        return -EINVAL;
    strcpy(name, target);
    return 0;
}

static int times(const char *path, const struct timespec stamp[2], struct fuse_file_info *file)
{
    (void)stamp;
    (void)file;
    return named(path) ? 0 : -ENOENT;
}

int main(int argc, char **argv)
{
    const struct fuse_operations ops = {
        .getattr = info, .readdir = list, .create = create, .open = open_file,
        .read = read_file, .write = write_file, .truncate = resize,
        .unlink = unlink_file, .rename = rename_file, .utimens = times,
    };
    if (argc != 5)
        return 2;
    char *end;
    errno = 0;
    long long requested = strtoll(argv[2], &end, 10);
    if (errno || *end || requested < 0 || requested > 2147483648LL)
        return 2;
    cap = requested;
    output = atoi(argv[3]);
    struct stat st;
    if (output < 3 || fstat(output, &st) || !S_ISREG(st.st_mode) || st.st_size)
        return 2;

    pid_t parent = getppid();
    if ((long long)parent != atoll(argv[4]) || prctl(PR_SET_PDEATHSIG, SIGTERM) || getppid() != parent)
        return 1;
    char *mount_args[] = {argv[0], "-f", "-s", "-o", "nodev,nosuid,noexec,auto_unmount", argv[1]};
    return fuse_main(6, mount_args, &ops, NULL);
}
