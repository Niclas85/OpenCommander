// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <windows.h>
#include <winioctl.h>
#include <cstdint>

namespace oc_ext {
constexpr GUID linux_data = {0x0fc63daf,0x8483,0x4772,{0x8e,0x79,0x3d,0x69,0xd8,0x47,0x7d,0xe4}};

// The device number by itself is not persistent. Never lock a replacement
// based only on its path, and never trust the pre-lock observation for I/O.
template<class Device>
uint64_t lock_partition(Device& device, DWORD disk, DWORD index, const GUID& id, bool write) {
    if (!index || IsEqualGUID(id, GUID_NULL)) return 0;
    auto inspect = [&](PARTITION_INFORMATION_EX& p) {
        STORAGE_DEVICE_NUMBER n{};
        GET_LENGTH_INFORMATION size{};
        DISK_GEOMETRY geometry{};
        return device.ctl(IOCTL_STORAGE_GET_DEVICE_NUMBER, &n, sizeof n)
            && n.DeviceType == FILE_DEVICE_DISK && n.DeviceNumber == disk && n.PartitionNumber == index
            && device.ctl(IOCTL_DISK_GET_PARTITION_INFO_EX, &p, sizeof p)
            && p.PartitionStyle == PARTITION_STYLE_GPT && p.PartitionNumber == index
            && IsEqualGUID(p.Gpt.PartitionType, linux_data) && IsEqualGUID(p.Gpt.PartitionId, id)
            && (!write || !(p.Gpt.Attributes & GPT_BASIC_DATA_ATTRIBUTE_READ_ONLY))
            && p.StartingOffset.QuadPart > 0 && p.StartingOffset.QuadPart % 512 == 0
            && p.PartitionLength.QuadPart >= 1024*1024 && p.PartitionLength.QuadPart % 512 == 0
            && device.ctl(IOCTL_DISK_GET_DRIVE_GEOMETRY, &geometry, sizeof geometry)
            && geometry.BytesPerSector == 512
            && device.ctl(IOCTL_DISK_GET_LENGTH_INFO, &size, sizeof size)
            && size.Length.QuadPart == p.PartitionLength.QuadPart;
    };
    PARTITION_INFORMATION_EX before{}, locked{};
    if (!inspect(before) || !device.ctl(FSCTL_LOCK_VOLUME) || !inspect(locked)
        || before.StartingOffset.QuadPart != locked.StartingOffset.QuadPart
        || before.PartitionLength.QuadPart != locked.PartitionLength.QuadPart
        || before.Gpt.Attributes != locked.Gpt.Attributes) return 0;
    return static_cast<uint64_t>(locked.PartitionLength.QuadPart);
}
}
