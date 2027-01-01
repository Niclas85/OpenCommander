"""Build the standalone GPL driver with x64 MSVC, using verified source archives."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import urllib.request

HERE = Path(__file__).resolve().parent
out = Path(sys.argv[1]).resolve()
out.mkdir(parents=True, exist_ok=True)
os.chdir(out)


def dependency(repo, revision, sha, files):
    name = repo.split('/')[1]
    archive = Path(os.environ.get('OC_EXT_CACHE', '.')) / (name + '.tar.gz')
    if not archive.exists():
        urllib.request.urlretrieve(f'https://codeload.github.com/{repo}/tar.gz/{revision}', archive)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != sha:
        raise ValueError(f'Archive digest mismatch: {archive}')
    with tarfile.open(archive) as data:
        for item in data:
            rel = item.name.partition('/')[2]
            if item.isfile() and re.fullmatch(files, rel):
                path = Path('deps', name, rel)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data.extractfile(item).read())


dependency('Mateuscruz19/Ext4Windows', 'e49edd511b062d961dee9a7b5d2b5e2802ea46ba',
           'aa1a1daf6d13cca920ac01e2cd98efad4804900987e09c7299e65401163bb021',
           r'LICENSE|src/(ext4_filesystem\.(hpp|cpp)|debug_log.hpp|utils.hpp)')
dependency('Mateuscruz19/lwext4', '5b38dee8a8d97abc48c155ba8fc8aa714e458413',
           '73df39a6211d9d83f872dac52b5da1e7afc24c9392918a3ee15831c72443a925',
           r'LICENSE|src/\w+\.c|include/(?:\w+/)*\w+\.h')
dependency('winfsp/winfsp', 'bcc52225ec7e6a9f5c889b5cdb8051adf41c4b91',
           '099ddf846b5084110dbbc864e4c6639d856aa544a9895ac0adbe28a3da4d5297',
           r'License.txt|inc/winfsp/\w+\.h')

# Partial writes into a hole must not inherit bytes from a recycled block.
# Limit this adaptation to the two partial-block paths in the pinned lwext4.
core = Path('deps/lwext4/src/ext4.c')
source = core.read_text(encoding='utf8')
partial = 'ext4_fs_init_inode_dblk_idx(&ref, iblk_idx, &fblk);'
if source.count(partial) != 2:
    raise RuntimeError('Review partial write handling for this lwext4 revision')
source = source.replace(partial, 'oc_partial_block(&ref, iblk_idx, &fblk, block_size);')
pos = source.index('int ext4_fwrite(')
source = source[:pos] + '''static int oc_partial_block(struct ext4_inode_ref *ref, ext4_lblk_t index,
                            ext4_fsblk_t *physical, uint32_t size)
{
    static const uint8_t zero[4096] = {0};
    if (size > sizeof(zero))
        return EIO;
    int rc = ext4_fs_get_inode_dblk_idx(ref, index, physical, true);
    if (rc != EOK || *physical)
        return rc;
    rc = ext4_fs_init_inode_dblk_idx(ref, index, physical);
    if (rc != EOK)
        return rc;
    if (!*physical)
        return EIO;
    return ext4_block_writebytes(ref->fs->bdev, *physical * size, zero, size);
}

''' + source[pos:]
core.write_text(source, encoding='utf8')

# Do not link upstream's setup, updater, server, elevation or device access.
src = Path('deps/Ext4Windows/src/ext4_filesystem.cpp')
code = src.read_text(encoding='utf8')
code = code.replace('#include "winfsp_setup.hpp"', '#include "host.hpp"')
start = code.index('        // Map ext4 permissions for Everyone')
end = code.index('        if (*PSecurityDescriptorSize', start)
code = code[:start] + '''        PSECURITY_DESCRIPTOR sd = nullptr;
        ULONG sd_size = 0;
        if (!private_descriptor(owner_mask, &sd, &sd_size))
            return STATUS_ACCESS_DENIED;

''' + code[end:]
code = code.replace('dbg("Unmount: ext4_journal_stop', 'if (rc) io_failed = true;\n            dbg("Unmount: ext4_journal_stop')
code = code.replace('        ext4_cache_flush(mount_point_.c_str());\n        ext4_umount(mount_point_.c_str());',
                    '        if (ext4_cache_flush(mount_point_.c_str())) io_failed = true;\n'
                    '        if (ext4_umount(mount_point_.c_str())) io_failed = true;')
code = code.replace('        ext4_cache_flush(self->mount_point_.c_str());',
                    '        if (ext4_cache_flush(self->mount_point_.c_str()) || !oc_flush_device()) { io_failed = true; return STATUS_IO_DEVICE_ERROR; }', 1)
code = code.replace('        ext4_cache_flush(self->mount_point_.c_str());',
                    '        if (ext4_cache_flush(self->mount_point_.c_str())) io_failed = true;')
# Check for outstanding file contexts under the same mutex as the callbacks.
header = src.with_suffix('.hpp')
text = header.read_text(encoding='utf8')
text = text.replace('    bool is_directory;', '    bool can_modify;\n    bool is_directory;')
code = code.replace('    *PFileContext = ctx;', '''    ctx->can_modify = (GrantedAccess & (DELETE | FILE_WRITE_ATTRIBUTES | FILE_WRITE_EA)) ||
                      (CreateOptions & FILE_DELETE_ON_CLOSE);
    *PFileContext = ctx;''')
text = text.replace('    void Unmount();', '''    void Unmount();
    bool BeginStop() {
        std::lock_guard<std::mutex> lock(global_ext4_mutex());
        // Qt and Windows retain read-only directory notifications after
        // navigation. No data can be pending on these handles. Block all
        // files and writable metadata/delete handles before stopping opens.
        for (void *item : valid_contexts_) {
            auto *ctx = static_cast<Ext4FileContext*>(item);
            if (!ctx->is_directory || ctx->can_modify) return false;
        }
        stopping_ = true;
        return true;
    }
    bool stopping_ = false;''')
header.write_text(text, encoding='utf8')
for method in ('OnCreate', 'OnOpen'):
    where = code.index('std::lock_guard', code.index('Ext4FileSystem::' + method + '('))
    k = code.index(';', where) + 1
    code = code[:k] + '\n    if (GetSelf(FileSystem)->stopping_) return STATUS_DEVICE_NOT_READY;' + code[k:]
code = code.replace('    volume_params.ReadOnlyVolume =',
                    '    volume_params.FlushAndPurgeOnCleanup = TRUE;\n    volume_params.ReadOnlyVolume =')
src.write_text(code, encoding='utf8')
imports = sorted(set(re.findall(r'\b(Fsp\w+)\(', code)))
Path('fsp.def').write_text('LIBRARY winfsp-x64.dll\nEXPORTS\n' + '\n'.join(imports) + '\n')
subprocess.run(['lib', '/nologo', '/machine:x64', '/def:fsp.def', '/out:fsp.lib'], check=True)
cfg = Path('deps/lwext4/include/generated/ext4_config.h')
cfg.parent.mkdir(exist_ok=True)
cfg.write_text('''#define CONFIG_DEBUG_PRINTF 0
#define CONFIG_DEBUG_ASSERT 0
#define CONFIG_HAVE_OWN_OFLAGS 1
#define CONFIG_HAVE_OWN_ERRNO 0
#define CONFIG_BLOCK_DEV_CACHE_SIZE 128
''')
flags = ['cl', '/nologo', '/utf-8', '/MT', '/O2', '/GS', '/guard:cf', '/D_CRT_SECURE_NO_WARNINGS',
         '/DNOMINMAX', '/DUNICODE', '/D_UNICODE', '/Ideps/lwext4/include', '/Ideps/winfsp/inc',
         '/Ideps/Ext4Windows/src', '/I' + str(HERE)]
subprocess.run(flags + ['/std:c++17', '/EHsc', HERE / 'test_partition.cpp',
                        'uuid.lib', '/Fe:test_partition.exe'], check=True)
subprocess.run([str(out / 'test_partition.exe')], check=True)
subprocess.run(flags + ['/std:c11', '/c', *Path('deps/lwext4/src').glob('*.c')], check=True)
subprocess.run(flags + ['/std:c++17', '/EHsc', src, HERE / 'driver.cpp',
                       *[p.stem+'.obj' for p in Path('deps/lwext4/src').glob('*.c')],
                       'fsp.lib', 'delayimp.lib', 'advapi32.lib', 'ole32.lib', 'shell32.lib', 'user32.lib',
                       '/Fe:OpenCommanderExt.exe', '/link', '/guard:cf', '/DYNAMICBASE',
                       '/DELAYLOAD:winfsp-x64.dll'], check=True)
print(hashlib.sha256(Path('OpenCommanderExt.exe').read_bytes()).hexdigest())
