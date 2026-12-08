#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "ext4.h"
#include "ext4_inode.h"
#include "file_dev.h"

static void check(int condition, const char *description) {
    if (!condition) {
        fprintf(stderr, "FAIL %s\n", description);
        exit(1);
    }
}

static int exact_target(const char *name, const char *target) {
    char bytes[128];
    size_t count = 0;
    return ext4_readlink(name, bytes, sizeof(bytes), &count) == 0 &&
           count == strlen(target) && memcmp(bytes, target, count) == 0;
}

int main(int argc, char **argv) {
    check(argc == 2, "temporary image pathname");
    file_dev_name_set(argv[1]);
    check(ext4_device_register(file_dev_get(), "fixture") == 0, "register image");
    check(ext4_mount("fixture", "/test/", false) == 0, "open image");
    check(ext4_recover("/test/") == 0 && ext4_journal_start("/test/") == 0, "start journal");

    const char *short_name = "/test/ShortLink";
    const char *short_target = "Grüsse 日本語 %.txt";
    const char attribute[] = "user.opencommander-proof";
    char metadata[300];
    memset(metadata, 0x57, sizeof(metadata));
    check(ext4_fsymlink(short_target, short_name) == 0, "create short link");
    check(exact_target(short_name, short_target), "exact short link target before metadata");
    check(ext4_setxattr(short_name, attribute, sizeof(attribute) - 1, metadata, sizeof(metadata)) == 0,
          "write short link xattr");

    struct ext4_sblock *superblock = NULL;
    struct ext4_inode inode;
    uint32_t inode_number = 0;
    check(ext4_get_sblock("/test/", &superblock) == 0 && superblock, "read superblock");
    check(ext4_raw_inode_fill(short_name, &inode_number, &inode) == 0, "read short link inode");
    check(ext4_inode_get_file_acl(&inode, superblock) != 0, "xattr occupies an external block");
    check(exact_target(short_name, short_target), "exact short link target with external xattrs");
    check(ext4_fremove(short_name) == 0, "unlink short link with external xattrs");

    const char *long_name = "/test/LongLink";
    char long_target[102];
    memset(long_target, 'L', sizeof(long_target) - 1);
    long_target[sizeof(long_target) - 1] = '\0';
    check(ext4_fsymlink(long_target, long_name) == 0, "create long link");
    check(ext4_setxattr(long_name, attribute, sizeof(attribute) - 1, metadata, sizeof(metadata)) == 0,
          "write long link xattr");
    check(exact_target(long_name, long_target), "exact target of long link with external xattrs");
    check(ext4_journal_stop("/test/") == 0 && ext4_umount("/test/") == 0, "flush and close image");
    puts("PASS exact short and long link targets with external xattrs and safe unlink");
    return 0;
}
