// SPDX-License-Identifier: GPL-2.0-or-later
// This test executable opens no device. Simulate only the OS control replies.
#include "partition.hpp"
#include <cstdio>
#include <cstdlib>

namespace {
constexpr GUID fixture = {0x394f6b3b,0x73d4,0x473e,{0xbb,0x95,0xd4,0xd3,0x40,0x46,0xf2,0x1f}};
constexpr LONGLONG size = 16*1024*1024;
struct Reply {
    STORAGE_DEVICE_NUMBER n{FILE_DEVICE_DISK, 23, 1};
    PARTITION_INFORMATION_EX p{};
    DISK_GEOMETRY geometry{};
    GET_LENGTH_INFORMATION length{};
    DWORD deny = 0;

    Reply() {
        p.PartitionNumber = 1;
        p.PartitionStyle = PARTITION_STYLE_GPT;
        p.Gpt.PartitionType = oc_ext::linux_data;
        p.Gpt.PartitionId = fixture;
        p.StartingOffset.QuadPart = 1024*1024;
        p.PartitionLength.QuadPart = length.Length.QuadPart = size;
        geometry.BytesPerSector = 512;
    }
};

struct Device {
    Reply before, after;
    bool busy = false;
    int locks = 0;

    bool ctl(DWORD code, void* data = nullptr, DWORD bytes = 0) {
        const auto& r = locks ? after : before;
        if (code == r.deny) return false;
        auto copy = [&](const auto& value) {
            if (!data || sizeof value != bytes) std::abort();
            memcpy(data, &value, bytes);
            return true;
        };
        switch (code) {
            case IOCTL_STORAGE_GET_DEVICE_NUMBER: return copy(r.n);
            case IOCTL_DISK_GET_PARTITION_INFO_EX: return copy(r.p);
            case IOCTL_DISK_GET_DRIVE_GEOMETRY: return copy(r.geometry);
            case IOCTL_DISK_GET_LENGTH_INFO: return copy(r.length);
            case FSCTL_LOCK_VOLUME: ++locks; return !busy;
            default: std::abort();
        }
    }
};

int checks = 0;
void check(Device d, bool write, uint64_t expected, int locks) {
    ++checks;
    if (oc_ext::lock_partition(d,23,1,fixture,write) != expected || d.locks != locks) {
        std::fprintf(stderr, "Failed partition case %d\n", checks);
        std::exit(1);
    }
}
template<class F> void reject(F change) {
    Device first, second;
    change(first.before);
    change(second.after);
    check(first,true,0,0);
    check(second,true,0,1);
}
}

int main() {
    check({},true,size,1);
    check({},false,size,1);
    Device busy;
    busy.busy = true;
    check(busy,true,0,1);
    Device ro;
    ro.before.p.Gpt.Attributes = ro.after.p.Gpt.Attributes = GPT_BASIC_DATA_ATTRIBUTE_READ_ONLY;
    check(ro,false,size,1);
    check(ro,true,0,0);
    reject([](Reply& r){ r.n.DeviceType = FILE_DEVICE_CD_ROM; });
    reject([](Reply& r){ r.n.DeviceNumber++; });
    reject([](Reply& r){ r.n.PartitionNumber++; });
    reject([](Reply& r){ r.p.PartitionNumber++; });
    reject([](Reply& r){ r.p.PartitionStyle = PARTITION_STYLE_MBR; });
    reject([](Reply& r){ r.p.Gpt.PartitionType = GUID_NULL; });
    reject([](Reply& r){ r.p.Gpt.PartitionId.Data1++; });
    reject([](Reply& r){ r.p.Gpt.Attributes = GPT_BASIC_DATA_ATTRIBUTE_READ_ONLY; });
    reject([](Reply& r){ r.geometry.BytesPerSector = 4096; });
    reject([](Reply& r){ r.p.StartingOffset.QuadPart = 0; });
    reject([](Reply& r){ r.p.StartingOffset.QuadPart++; });
    reject([](Reply& r){ r.length.Length.QuadPart--; });
    reject([](Reply& r){ r.length.Length.QuadPart = r.p.PartitionLength.QuadPart = -512; });
    reject([](Reply& r){ r.length.Length.QuadPart = r.p.PartitionLength.QuadPart = size+1; });
    reject([](Reply& r){ r.deny = IOCTL_STORAGE_GET_DEVICE_NUMBER; });
    reject([](Reply& r){ r.deny = IOCTL_DISK_GET_PARTITION_INFO_EX; });
    reject([](Reply& r){ r.deny = IOCTL_DISK_GET_DRIVE_GEOMETRY; });
    reject([](Reply& r){ r.deny = IOCTL_DISK_GET_LENGTH_INFO; });
    Device moved, resized, flags;
    moved.after.p.StartingOffset.QuadPart += 512;
    resized.after.p.PartitionLength.QuadPart = resized.after.length.Length.QuadPart = size+512;
    flags.after.p.Gpt.Attributes = GPT_BASIC_DATA_ATTRIBUTE_HIDDEN;
    check(moved,true,0,1);
    check(resized,true,0,1);
    check(flags,true,0,1);
    std::printf("%d partition policy checks passed (simulated Windows control replies)\n", checks);
}
