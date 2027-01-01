// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <atomic>
#include <shlobj.h>

inline std::atomic_bool io_failed{false};
inline std::wstring user;
inline HANDLE oc_device = INVALID_HANDLE_VALUE;
inline bool oc_flush_device() {
    return !io_failed && FlushFileBuffers(oc_device);
}

inline bool private_descriptor(DWORD mask, PSECURITY_DESCRIPTOR *sd, ULONG *size) {
    wchar_t text[512];
    if (user.empty() || swprintf_s(text, L"O:%lsG:SYD:P(A;;0x%08lx;;;%ls)",
                                   user.c_str(), mask, user.c_str()) < 0) return false;
    return ConvertStringSecurityDescriptorToSecurityDescriptorW(text, SDDL_REVISION_1, sd, size);
}

namespace ext4windows {
inline bool load_winfsp() {
    if (!SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_SYSTEM32)) return false;
    wchar_t path[MAX_PATH];
    if (FAILED(SHGetFolderPathW(nullptr, CSIDL_PROGRAM_FILESX86, nullptr, 0, path))) return false;
    // Preload the signed system installation before the first delayed import.
    auto dll = std::wstring(path) + L"\\WinFsp\\bin\\winfsp-x64.dll";
    return LoadLibraryExW(dll.c_str(), nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32) != nullptr;
}
}
