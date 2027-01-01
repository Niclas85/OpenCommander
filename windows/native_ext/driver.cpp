// SPDX-License-Identifier: GPL-2.0-or-later
// OpenCommander native ext host. One bounded device, one drive, one lifetime.
#include "ext4_filesystem.hpp"
#include "host.hpp"
#include <winioctl.h>
#include <cstdio>
#include <memory>
extern "C" {
#include <ext4_crc32.h>
#include <ext4_errno.h>
}

namespace {
struct Handle {
    HANDLE h = INVALID_HANDLE_VALUE;
    ~Handle() { if (h != INVALID_HANDLE_VALUE) CloseHandle(h); }
    bool ctl(DWORD code, void* data = nullptr, DWORD length = 0) const {
        DWORD count = 0;
        return DeviceIoControl(h, code, nullptr, 0, data, length, &count, nullptr)
            && count >= length;
    }
};

bool identify() {
    Handle token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token.h)) return false;
    alignas(TOKEN_USER) BYTE data[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE];
    DWORD count;
    PWSTR str;
    if (!GetTokenInformation(token.h, TokenUser, data, sizeof data, &count) ||
        !ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER*>(data)->User.Sid, &str)) return false;
    user = str;
    LocalFree(str);
    return true;
}

struct Backend {
    Handle disk;
    uint64_t length = 0;
    bool writable = false;
    bool raw = false;
    std::mutex lock;
    ext4_blockdev_iface iface{};
    ext4_blockdev dev{};
    BYTE scratch[512]{};

    Backend() {
        dev.bdif = &iface;
        iface.p_user = this;
        iface.ph_bsize = sizeof scratch;
        iface.ph_bbuf = scratch;
        iface.open = [](ext4_blockdev* d) {
            auto& b = get(d);
            d->part_offset = 0;
            d->part_size = b.length;
            d->bdif->ph_bcnt = b.length / 512;
            return 0;
        };
        iface.close = [](ext4_blockdev* d) { return get(d).flush() ? 0 : EIO; };
        iface.bread = [](ext4_blockdev* d, void* buf, uint64_t id, uint32_t count) {
            return get(d).transfer(buf, id, count, false);
        };
        iface.bwrite = [](ext4_blockdev* d, const void* buf, uint64_t id, uint32_t count) {
            return get(d).transfer(const_cast<void*>(buf), id, count, true);
        };
    }
    static Backend& get(ext4_blockdev* d) { return *static_cast<Backend*>(d->bdif->p_user); }

    bool flush() {
        if (writable && !FlushFileBuffers(disk.h)) io_failed = true;
        return !io_failed;
    }

    int transfer(void* bytes, uint64_t id, uint32_t n, bool write) {
        if (write && !writable) return EROFS;
        std::lock_guard<std::mutex> guard(lock);
        if (io_failed || n > MAXDWORD / 512 || id > length/512 || n > length/512-id) {
            io_failed = true;
            return EIO;
        }
        LARGE_INTEGER pos{};
        pos.QuadPart = id*512;
        DWORD done = 0;
        // Windows opens volumes unbuffered. Align both the address and transfer size.
        std::unique_ptr<void, decltype(&_aligned_free)> aligned(nullptr, &_aligned_free);
        void* buffer = bytes;
        if (raw && (reinterpret_cast<uintptr_t>(bytes) % 4096)) {
            aligned.reset(_aligned_malloc(size_t(n)*512, 4096));
            if (!aligned) { io_failed = true; return EIO; }
            buffer = aligned.get();
            if (write) memcpy(buffer,bytes,size_t(n)*512);
        }
        if (!SetFilePointerEx(disk.h, pos, nullptr, FILE_BEGIN) ||
            !(write ? WriteFile(disk.h, buffer, n*512, &done, nullptr)
                    : ReadFile(disk.h, buffer, n*512, &done, nullptr)) || done != n*512) {
            io_failed = true;
            return EIO;
        }
        if (!write && aligned) memcpy(bytes,buffer,size_t(n)*512);
        return 0;
    }

    bool image(const std::wstring& path, bool rw) {
        if (path.size() < 8 || !iswalpha(path[0]) || path.substr(1,2) != L":\\" ||
            path.find(L':',2) != path.npos || _wcsicmp(path.c_str()+path.size()-4,L".img")) return false;
        disk.h = CreateFileW(path.c_str(), GENERIC_READ | (rw ? GENERIC_WRITE : 0), 0,
                             nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT |
                             FILE_FLAG_WRITE_THROUGH, nullptr);
        BY_HANDLE_FILE_INFORMATION info{};
        LARGE_INTEGER size{};
        if (GetFileType(disk.h) != FILE_TYPE_DISK ||
            !GetFileInformationByHandle(disk.h,&info) ||
            (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
            info.nNumberOfLinks != 1 || !GetFileSizeEx(disk.h,&size) || size.QuadPart <= 0) return false;
        length = size.QuadPart;
        return true;
    }

    // Resolve the numbered partition only. Never open a whole physical disk.
    bool volume(const std::wstring& key, const wchar_t* expected, bool rw) {
        GUID partition{};
        unsigned number = 0, index = 0;
        if (key.size()>11 || swscanf_s(key.c_str(), L"%5u:%5u", &number, &index)!=2 ||
            key != std::to_wstring(number)+L":"+std::to_wstring(index) || !index ||
            wcslen(expected)!=38 || expected[0]!=L'{' ||
            FAILED(CLSIDFromString(expected,&partition)) || IsEqualGUID(partition,GUID_NULL)) return false;
        auto path = L"\\\\?\\GLOBALROOT\\Device\\Harddisk"+std::to_wstring(number)
                  + L"\\Partition"+std::to_wstring(index);
        raw = true;
        disk.h = CreateFileW(path.c_str(), GENERIC_READ | (rw ? GENERIC_WRITE : 0),
                             FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
                             FILE_FLAG_WRITE_THROUGH, nullptr);
        constexpr GUID linuxData = {0x0fc63daf,0x8483,0x4772,{0x8e,0x79,0x3d,0x69,0xd8,0x47,0x7d,0xe4}};
        PARTITION_INFORMATION_EX part{};
        DISK_GEOMETRY geom{};
        GET_LENGTH_INFORMATION size{};
        if (!disk.ctl(FSCTL_LOCK_VOLUME) ||
            !disk.ctl(IOCTL_DISK_GET_PARTITION_INFO_EX,&part,sizeof part) ||
            part.PartitionStyle!=PARTITION_STYLE_GPT || part.PartitionNumber!=index ||
            !IsEqualGUID(linuxData,part.Gpt.PartitionType) ||
            !IsEqualGUID(partition,part.Gpt.PartitionId) ||
            (rw && (part.Gpt.Attributes & GPT_BASIC_DATA_ATTRIBUTE_READ_ONLY)) ||
            !disk.ctl(IOCTL_DISK_GET_DRIVE_GEOMETRY,&geom,sizeof geom) || geom.BytesPerSector!=512 ||
            !disk.ctl(IOCTL_DISK_GET_LENGTH_INFO,&size,sizeof size) ||
            size.Length.QuadPart != part.PartitionLength.QuadPart || size.Length.QuadPart<=0) return false;
        length = size.Length.QuadPart;
        return true;
    }

    bool preflight(bool rw) {
        alignas(4096) BYTE sb[1024];
        if (length%512 || length<1024*1024 || transfer(sb,2,2,false)) return false;
        auto u32 = [&](size_t off) { uint32_t v; memcpy(&v,sb+off,4); return v; };
        auto u16 = [&](size_t off) { uint16_t v; memcpy(&v,sb+off,2); return v; };
        const auto incompat = u32(96), ro = u32(100);
        if (u16(56)!=0xef53 || u16(58)!=1 || u32(232) || (incompat & ~EXT4_SUPPORTED_FINCOM) ||
            (ro & 0x10000) || u32(24)>2 || u32(28)!=u32(24) ||
            !u32(32) || !u32(40) || !u32(0)) return false;
        if (rw && (ro & ~EXT4_SUPPORTED_FRO_COM)) return false;
        uint64_t blocks = u32(4);
        if (incompat & 0x80) blocks |= uint64_t(u32(336)) << 32;
        if (!blocks || blocks > length / (1024u << u32(24))) return false;
        return !(ro & 0x400) || (sb[373]==1 && ext4_crc32c(~0u,sb,1020)==u32(1020));
    }
};
}

int run(int argc, wchar_t** argv) {
    if (argc < 5 || !identify()) return 2;
    const std::wstring mode(argv[1]), kind(argv[2]), drive(argv[4]);
    const bool rw = mode==L"rw";
    if ((!rw && mode!=L"ro") || drive.size()!=2 || drive[1]!=L':' ||
        drive[0]<L'D' || drive[0]>L'Z') return 2;
    wchar_t target[4096];
    if (QueryDosDeviceW(drive.c_str(),target,4096) || GetLastError()!=ERROR_FILE_NOT_FOUND) return 3;
    Backend b;
    if (kind==L"image" && argc==5) {
        if (!b.image(argv[3],rw)) return 4;
    } else if (kind==L"volume" && argc==6) {
        if (!b.volume(argv[3],argv[5],rw)) return 5;
    } else return 2;
    if (!b.preflight(rw)) return 6;
    if (!ext4windows::load_winfsp()) return 7;
    if (b.raw) {
        const auto prompt = std::wstring(L"Linux GPT ") + argv[3] + L"  →  " + drive
            + (rw ? L"  (READ / WRITE)\n\nOnly proceed with a trusted volume, a current backup and Linux fully shut down."
                  : L"  (READ ONLY)\n\nOnly open a trusted volume.")
            + L"\n\nMount this partition?";
        if (MessageBoxW(nullptr,prompt.c_str(),L"OpenCommander · ext",MB_YESNO | MB_DEFBUTTON2 | MB_ICONWARNING)!=IDYES)
            return 10;
    }
    b.writable = rw;
    Ext4FileSystem fs;
    NTSTATUS status = fs.Mount(&b.dev,drive.c_str(),!rw);
    if (status!=0) {
        fprintf(stderr,"Mount error %08lx\n",static_cast<unsigned long>(status));
        return 8;
    }
    if (b.raw) {
        auto text = drive + L"   •   Linux GPT " + argv[3] +
            L"\n\nClose files and leave the drive in both panes. Click OK to unmount.";
        for (;;) {
            MessageBoxW(nullptr, text.c_str(), L"OpenCommander · ext", MB_OK | MB_ICONINFORMATION);
            if (fs.BeginStop()) break;
            text = drive + L" is still in use. Close all files and try again.";
        }
        fs.Unmount();
        return b.flush() ? 0 : 9;
    }
    puts("READY");
    fflush(stdout);
    char cmd[32];
    while (fgets(cmd,sizeof cmd,stdin)) {
        if (strcmp(cmd,"stop\n")!=0) continue;
        if (fs.BeginStop()) {
            fs.Unmount();
            return b.flush() ? 0 : 9;
        }
        puts("BUSY");
        fflush(stdout);
    }
    fs.Unmount();
    return b.flush() ? 0 : 9;
}

int wmain(int argc, wchar_t** argv) {
    int code = run(argc, argv);
    if (argc>=3 && !wcscmp(argv[2],L"volume") && code && code!=10) {
        const wchar_t* message = code==5 ? L"Cannot lock or verify this Linux partition. Check permissions and close other mounts."
            : code==6 ? L"Unsupported or unclean ext filesystem. Check the volume in Linux."
            : code==7 ? L"WinFsp is missing."
            : code==9 ? L"Write error. Check the volume in Linux before using it again."
            : L"Mount failed. Check the selected drive and file system.";
        MessageBoxW(nullptr,message,L"OpenCommander · ext",MB_OK | MB_ICONERROR);
    }
    return code;
}
