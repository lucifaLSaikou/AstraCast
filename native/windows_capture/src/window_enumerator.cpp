#include "internal.h"

#include <windows.h>
#include <dwmapi.h>
#include <dxgi1_2.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstring>
#include <string>
#include <vector>

using Microsoft::WRL::ComPtr;

namespace astracast {

std::string WideToUtf8(const std::wstring& w) {
    if (w.empty()) return {};
    int needed = WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), out.data(), needed, nullptr, nullptr);
    return out;
}

static void CopyStrField(char* dst, size_t dstSize, const std::string& src) {
    if (dstSize == 0) return;
    size_t n = std::min(dstSize - 1, src.size());
    std::memcpy(dst, src.data(), n);
    dst[n] = '\0';
}

struct EnumWindowsCtx {
    std::vector<AstraSourceInfo>* list = nullptr;
    int maxTotal = 0;
};

static BOOL CALLBACK EnumWindowsProc(HWND hwnd, LPARAM lParam) {
    auto* ctx = reinterpret_cast<EnumWindowsCtx*>(lParam);
    if (!ctx || !ctx->list || static_cast<int>(ctx->list->size()) >= ctx->maxTotal) {
        return FALSE;
    }

    if (!IsWindowVisible(hwnd) || IsIconic(hwnd)) {
        return TRUE;
    }
    if (GetWindow(hwnd, GW_OWNER) != nullptr) {
        return TRUE;
    }
    LONG_PTR exStyle = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (exStyle & WS_EX_TOOLWINDOW) {
        return TRUE;
    }

    // Skip cloaked UWP background windows
    DWORD cloaked = 0;
    if (SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) && cloaked != 0) {
        return TRUE;
    }

    int titleLen = GetWindowTextLengthW(hwnd);
    if (titleLen <= 0) {
        return TRUE;
    }

    RECT rect{};
    if (!GetWindowRect(hwnd, &rect)) {
        return TRUE;
    }
    int w = rect.right - rect.left;
    int h = rect.bottom - rect.top;
    if (w < 160 || h < 120) {
        return TRUE;
    }

    std::wstring title(static_cast<size_t>(titleLen) + 1, L'\0');
    int copied = GetWindowTextW(hwnd, title.data(), titleLen + 1);
    title.resize(static_cast<size_t>(std::max(0, copied)));
    if (title.empty() || title == L"Program Manager") {
        return TRUE;
    }

    AstraSourceInfo info{};
    info.kind = ASTRA_SOURCE_WINDOW;
    info.adapterIndex = -1;
    info.outputIndex = -1;
    info.hwnd = reinterpret_cast<uint64_t>(hwnd);
    info.width = w;
    info.height = h;
    info.isPrimary = 0;
    CopyStrField(info.name, sizeof(info.name), WideToUtf8(title));
    ctx->list->push_back(info);
    return TRUE;
}

} // namespace astracast

extern "C" ASTRA_API int32_t astra_list_sources(AstraSourceInfo* outSources, int32_t maxSources) {
    if (!outSources || maxSources <= 0) {
        return 0;
    }

    std::vector<AstraSourceInfo> sources;
    sources.reserve(static_cast<size_t>(maxSources));

    // 1. Enumerate physical / virtual displays via DXGI
    ComPtr<IDXGIFactory1> factory;
    if (SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) {
        int monitorOrdinal = 1;
        for (UINT ai = 0; static_cast<int>(sources.size()) < maxSources; ++ai) {
            ComPtr<IDXGIAdapter1> adapter;
            if (factory->EnumAdapters1(ai, &adapter) == DXGI_ERROR_NOT_FOUND) {
                break;
            }
            DXGI_ADAPTER_DESC1 adesc{};
            adapter->GetDesc1(&adesc);

            for (UINT oi = 0; static_cast<int>(sources.size()) < maxSources; ++oi) {
                ComPtr<IDXGIOutput> output;
                if (adapter->EnumOutputs(oi, &output) == DXGI_ERROR_NOT_FOUND) {
                    break;
                }
                DXGI_OUTPUT_DESC odesc{};
                if (FAILED(output->GetDesc(&odesc)) || !odesc.AttachedToDesktop) {
                    continue;
                }

                MONITORINFOEXW mi{};
                mi.cbSize = sizeof(mi);
                bool isPrimary = false;
                if (GetMonitorInfoW(odesc.Monitor, &mi)) {
                    isPrimary = (mi.dwFlags & MONITORINFOF_PRIMARY) != 0;
                }

                int w = odesc.DesktopCoordinates.right - odesc.DesktopCoordinates.left;
                int h = odesc.DesktopCoordinates.bottom - odesc.DesktopCoordinates.top;
                if (w <= 0 || h <= 0) continue;

                AstraSourceInfo info{};
                info.kind = ASTRA_SOURCE_MONITOR;
                info.adapterIndex = static_cast<int32_t>(ai);
                info.outputIndex = static_cast<int32_t>(oi);
                info.hwnd = 0;
                info.width = w;
                info.height = h;
                info.isPrimary = isPrimary ? 1 : 0;

                std::string label = "显示器 " + std::to_string(monitorOrdinal++) +
                    (isPrimary ? " (主屏) " : " ") +
                    std::to_string(w) + "x" + std::to_string(h) +
                    " [" + astracast::WideToUtf8(adesc.Description) + "]";
                astracast::CopyStrField(info.name, sizeof(info.name), label);
                sources.push_back(info);
            }
        }
    }

    // 2. Enumerate top-level capturable windows
    astracast::EnumWindowsCtx wctx{ &sources, maxSources };
    EnumWindows(astracast::EnumWindowsProc, reinterpret_cast<LPARAM>(&wctx));

    int32_t count = static_cast<int32_t>(std::min<size_t>(sources.size(), static_cast<size_t>(maxSources)));
    for (int32_t i = 0; i < count; ++i) {
        outSources[i] = sources[static_cast<size_t>(i)];
    }
    return count;
}
