#include "internal.h"

#include <windows.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <wrl/client.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

using Microsoft::WRL::ComPtr;

namespace astracast {

// Fast fixed-point BT.709 (Rec.709 limited range) BGRA -> NV12 conversion with nearest/box scaling.
void ConvertBgraToNv12Scaled(
    const uint8_t* bgra,
    int srcWidth,
    int srcHeight,
    int srcStride,
    bool bottomUp,
    uint8_t* dstNv12,
    int dstWidth,
    int dstHeight
) {
    uint8_t* yPlane = dstNv12;
    uint8_t* uvPlane = dstNv12 + static_cast<size_t>(dstWidth) * static_cast<size_t>(dstHeight);

    // Precompute source X mapping table for speed
    std::vector<int> mapX(static_cast<size_t>(dstWidth));
    for (int x = 0; x < dstWidth; ++x) {
        mapX[static_cast<size_t>(x)] = (x * srcWidth) / dstWidth;
    }

    for (int y = 0; y < dstHeight; ++y) {
        int sy = (y * srcHeight) / dstHeight;
        if (bottomUp) sy = srcHeight - 1 - sy;
        const uint8_t* srcRow = bgra + static_cast<size_t>(sy) * static_cast<size_t>(srcStride);
        uint8_t* yRow = yPlane + static_cast<size_t>(y) * static_cast<size_t>(dstWidth);

        if ((y & 1) == 0) {
            uint8_t* uvRow = uvPlane + static_cast<size_t>(y >> 1) * static_cast<size_t>(dstWidth);
            for (int x = 0; x < dstWidth; x += 2) {
                const uint8_t* p0 = srcRow + static_cast<size_t>(mapX[static_cast<size_t>(x)]) * 4;
                const uint8_t* p1 = srcRow + static_cast<size_t>(mapX[static_cast<size_t>(x + 1)]) * 4;

                int b0 = p0[0], g0 = p0[1], r0 = p0[2];
                int b1 = p1[0], g1 = p1[1], r1 = p1[2];

                // Rec.709 Y = 0.183R + 0.614G + 0.062B + 16
                yRow[x]     = static_cast<uint8_t>(((47 * r0 + 157 * g0 + 16 * b0 + 128) >> 8) + 16);
                yRow[x + 1] = static_cast<uint8_t>(((47 * r1 + 157 * g1 + 16 * b1 + 128) >> 8) + 16);

                int r = (r0 + r1) >> 1;
                int g = (g0 + g1) >> 1;
                int b = (b0 + b1) >> 1;

                // Rec.709 U/V
                int u = ((-26 * r - 87 * g + 112 * b + 128) >> 8) + 128;
                int v = ((112 * r - 102 * g - 10 * b + 128) >> 8) + 128;
                uvRow[x]     = static_cast<uint8_t>(std::clamp(u, 16, 240));
                uvRow[x + 1] = static_cast<uint8_t>(std::clamp(v, 16, 240));
            }
        } else {
            for (int x = 0; x < dstWidth; ++x) {
                const uint8_t* p = srcRow + static_cast<size_t>(mapX[static_cast<size_t>(x)]) * 4;
                int b = p[0], g = p[1], r = p[2];
                yRow[x] = static_cast<uint8_t>(((47 * r + 157 * g + 16 * b + 128) >> 8) + 16);
            }
        }
    }
}

namespace {

// ============================================================================
// Monitor Capturer: DXGI Desktop Duplication + GPU D3D11 VideoProcessor NV12
// with automatic GDI BitBlt fallback for virtual/restricted displays.
// ============================================================================
class DxgiMonitorCapturer final : public ScreenCapturer {
public:
    bool Initialize(const AstraStreamConfig& cfg, std::string& errOut) override {
        cfg_ = cfg;
        dstWidth_ = (cfg.targetWidth > 0 ? cfg.targetWidth : 1920) & ~1;
        dstHeight_ = (cfg.targetHeight > 0 ? cfg.targetHeight : 1080) & ~1;
        lastNv12_.assign(static_cast<size_t>(dstWidth_) * static_cast<size_t>(dstHeight_) * 3 / 2, 128);
        std::memset(lastNv12_.data(), 16, static_cast<size_t>(dstWidth_) * static_cast<size_t>(dstHeight_));

        if (InitDxgi(errOut)) {
            useDxgi_ = true;
            return true;
        }
        // Fallback cleanly to GDI screen capture if DXGI duplication is blocked (e.g. session 0 / virtual adapter)
        useDxgi_ = false;
        return InitGdiFallback(errOut);
    }

    bool CaptureNv12(Nv12Frame& outFrame, int timeoutMs, std::string& errOut) override {
        outFrame.width = dstWidth_;
        outFrame.height = dstHeight_;

        if (useDxgi_) {
            bool ok = CaptureDxgiFrame(timeoutMs, errOut);
            if (!ok) {
                // Try re-initializing DXGI once (handles UAC / resolution switches)
                ShutdownDxgi();
                std::string reErr;
                if (InitDxgi(reErr)) {
                    ok = CaptureDxgiFrame(timeoutMs, errOut);
                } else {
                    useDxgi_ = false;
                    InitGdiFallback(reErr);
                }
            }
        }

        if (!useDxgi_) {
            if (!CaptureGdiFrame(errOut)) {
                return false;
            }
        }

        outFrame.data = lastNv12_;
        return true;
    }

    void Shutdown() override {
        ShutdownDxgi();
        ShutdownGdi();
    }

private:
    bool InitDxgi(std::string& errOut) {
        ComPtr<IDXGIFactory1> factory;
        HRESULT hr = CreateDXGIFactory1(IID_PPV_ARGS(&factory));
        if (FAILED(hr)) {
            errOut = "CreateDXGIFactory1 failed";
            return false;
        }

        ComPtr<IDXGIAdapter1> adapter;
        ComPtr<IDXGIOutput> output;

        // Try requested adapter/output first, then auto-find primary attached output
        if (cfg_.adapterIndex >= 0 && cfg_.outputIndex >= 0) {
            if (SUCCEEDED(factory->EnumAdapters1(static_cast<UINT>(cfg_.adapterIndex), &adapter))) {
                adapter->EnumOutputs(static_cast<UINT>(cfg_.outputIndex), &output);
            }
        }
        if (!output) {
            adapter.Reset();
            for (UINT ai = 0; factory->EnumAdapters1(ai, &adapter) != DXGI_ERROR_NOT_FOUND; ++ai) {
                for (UINT oi = 0; adapter->EnumOutputs(oi, &output) != DXGI_ERROR_NOT_FOUND; ++oi) {
                    DXGI_OUTPUT_DESC od{};
                    if (SUCCEEDED(output->GetDesc(&od)) && od.AttachedToDesktop) {
                        break;
                    }
                    output.Reset();
                }
                if (output) break;
                adapter.Reset();
            }
        }
        if (!adapter || !output) {
            errOut = "No attached DXGI display output found";
            return false;
        }

        DXGI_OUTPUT_DESC odesc{};
        output->GetDesc(&odesc);
        srcWidth_ = odesc.DesktopCoordinates.right - odesc.DesktopCoordinates.left;
        srcHeight_ = odesc.DesktopCoordinates.bottom - odesc.DesktopCoordinates.top;
        monitorRect_ = odesc.DesktopCoordinates;

        const D3D_FEATURE_LEVEL levels[] = {
            D3D_FEATURE_LEVEL_11_1,
            D3D_FEATURE_LEVEL_11_0,
            D3D_FEATURE_LEVEL_10_1,
            D3D_FEATURE_LEVEL_10_0
        };
        UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
        hr = D3D11CreateDevice(
            adapter.Get(),
            D3D_DRIVER_TYPE_UNKNOWN,
            nullptr,
            flags,
            levels,
            static_cast<UINT>(std::size(levels)),
            D3D11_SDK_VERSION,
            &device_,
            nullptr,
            &context_
        );
        if (FAILED(hr)) {
            // Retry without VIDEO_SUPPORT flag for basic virtual adapters
            hr = D3D11CreateDevice(
                adapter.Get(),
                D3D_DRIVER_TYPE_UNKNOWN,
                nullptr,
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                levels,
                static_cast<UINT>(std::size(levels)),
                D3D11_SDK_VERSION,
                &device_,
                nullptr,
                &context_
            );
            if (FAILED(hr)) {
                errOut = "D3D11CreateDevice failed";
                return false;
            }
        }

        ComPtr<IDXGIOutput1> output1;
        hr = output.As(&output1);
        if (FAILED(hr)) {
            errOut = "QueryInterface IDXGIOutput1 failed";
            return false;
        }

        hr = output1->DuplicateOutput(device_.Get(), &duplication_);
        if (FAILED(hr)) {
            errOut = "DuplicateOutput failed (will use fallback)";
            return false;
        }

        // Try setting up GPU D3D11 VideoProcessor for zero-CPU BGRA -> NV12 scaling!
        InitGpuVideoProcessor();
        return true;
    }

    void InitGpuVideoProcessor() {
        useGpuVp_ = false;
        if (!device_ || !context_) return;

        if (FAILED(device_.As(&videoDevice_)) || FAILED(context_.As(&videoContext_))) {
            return;
        }

        D3D11_VIDEO_PROCESSOR_CONTENT_DESC desc{};
        desc.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
        desc.InputWidth = static_cast<UINT>(srcWidth_);
        desc.InputHeight = static_cast<UINT>(srcHeight_);
        desc.OutputWidth = static_cast<UINT>(dstWidth_);
        desc.OutputHeight = static_cast<UINT>(dstHeight_);
        desc.Usage = D3D11_VIDEO_USAGE_OPTIMAL_SPEED;

        if (FAILED(videoDevice_->CreateVideoProcessorEnumerator(&desc, &vpEnum_))) {
            return;
        }
        if (FAILED(videoDevice_->CreateVideoProcessor(vpEnum_.Get(), 0, &vp_))) {
            return;
        }

        // Allocate GPU NV12 output texture + CPU-readable NV12 staging texture
        D3D11_TEXTURE2D_DESC nvDesc{};
        nvDesc.Width = static_cast<UINT>(dstWidth_);
        nvDesc.Height = static_cast<UINT>(dstHeight_);
        nvDesc.MipLevels = 1;
        nvDesc.ArraySize = 1;
        nvDesc.Format = DXGI_FORMAT_NV12;
        nvDesc.SampleDesc.Count = 1;
        nvDesc.Usage = D3D11_USAGE_DEFAULT;
        nvDesc.BindFlags = D3D11_BIND_RENDER_TARGET;
        if (FAILED(device_->CreateTexture2D(&nvDesc, nullptr, &nv12GpuTex_))) {
            return;
        }

        D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC ovDesc{};
        ovDesc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
        ovDesc.Texture2D.MipSlice = 0;
        if (FAILED(videoDevice_->CreateVideoProcessorOutputView(nv12GpuTex_.Get(), vpEnum_.Get(), &ovDesc, &vpOutputView_))) {
            return;
        }

        nvDesc.Usage = D3D11_USAGE_STAGING;
        nvDesc.BindFlags = 0;
        nvDesc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        if (FAILED(device_->CreateTexture2D(&nvDesc, nullptr, &nv12StagingTex_))) {
            return;
        }

        useGpuVp_ = true;
    }

    bool CaptureDxgiFrame(int timeoutMs, std::string& errOut) {
        DXGI_OUTDUPL_FRAME_INFO frameInfo{};
        ComPtr<IDXGIResource> desktopRes;
        HRESULT hr = duplication_->AcquireNextFrame(static_cast<UINT>(timeoutMs), &frameInfo, &desktopRes);
        if (hr == DXGI_ERROR_WAIT_TIMEOUT) {
            // Static desktop — reuse lastNv12_ with zero CPU/GPU overhead!
            return true;
        }
        if (FAILED(hr)) {
            errOut = "AcquireNextFrame failed";
            return false;
        }

        ComPtr<ID3D11Texture2D> acquiredTex;
        hr = desktopRes.As(&acquiredTex);
        if (SUCCEEDED(hr) && acquiredTex) {
            if (useGpuVp_) {
                ConvertWithGpuVp(acquiredTex.Get());
            } else {
                ConvertWithStagingBgra(acquiredTex.Get());
            }
        }

        duplication_->ReleaseFrame();
        return true;
    }

    void ConvertWithGpuVp(ID3D11Texture2D* srcTex) {
        D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC ivDesc{};
        ivDesc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
        ivDesc.Texture2D.MipSlice = 0;
        ComPtr<ID3D11VideoProcessorInputView> inputView;
        if (FAILED(videoDevice_->CreateVideoProcessorInputView(srcTex, vpEnum_.Get(), &ivDesc, &inputView))) {
            useGpuVp_ = false;
            ConvertWithStagingBgra(srcTex);
            return;
        }

        D3D11_VIDEO_PROCESSOR_STREAM stream{};
        stream.Enable = TRUE;
        stream.pInputSurface = inputView.Get();

        RECT srcRect{ 0, 0, srcWidth_, srcHeight_ };
        RECT dstRect{ 0, 0, dstWidth_, dstHeight_ };
        videoContext_->VideoProcessorSetStreamSourceRect(vp_.Get(), 0, TRUE, &srcRect);
        videoContext_->VideoProcessorSetStreamDestRect(vp_.Get(), 0, TRUE, &dstRect);
        videoContext_->VideoProcessorSetOutputTargetRect(vp_.Get(), TRUE, &dstRect);

        if (FAILED(videoContext_->VideoProcessorBlt(vp_.Get(), vpOutputView_.Get(), 0, 1, &stream))) {
            useGpuVp_ = false;
            ConvertWithStagingBgra(srcTex);
            return;
        }

        context_->CopyResource(nv12StagingTex_.Get(), nv12GpuTex_.Get());
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (SUCCEEDED(context_->Map(nv12StagingTex_.Get(), 0, D3D11_MAP_READ, 0, &mapped))) {
            const uint8_t* src = static_cast<const uint8_t*>(mapped.pData);
            uint8_t* dstY = lastNv12_.data();
            for (int y = 0; y < dstHeight_; ++y) {
                std::memcpy(dstY + static_cast<size_t>(y) * dstWidth_, src + static_cast<size_t>(y) * mapped.RowPitch, static_cast<size_t>(dstWidth_));
            }
            const uint8_t* srcUV = src + static_cast<size_t>(dstHeight_) * mapped.RowPitch;
            uint8_t* dstUV = lastNv12_.data() + static_cast<size_t>(dstWidth_) * dstHeight_;
            for (int y = 0; y < dstHeight_ / 2; ++y) {
                std::memcpy(dstUV + static_cast<size_t>(y) * dstWidth_, srcUV + static_cast<size_t>(y) * mapped.RowPitch, static_cast<size_t>(dstWidth_));
            }
            context_->Unmap(nv12StagingTex_.Get(), 0);
        }
    }

    void ConvertWithStagingBgra(ID3D11Texture2D* srcTex) {
        D3D11_TEXTURE2D_DESC td{};
        srcTex->GetDesc(&td);
        if (!bgraStagingTex_ || stagingW_ != static_cast<int>(td.Width) || stagingH_ != static_cast<int>(td.Height)) {
            D3D11_TEXTURE2D_DESC sd = td;
            sd.Usage = D3D11_USAGE_STAGING;
            sd.BindFlags = 0;
            sd.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            sd.MiscFlags = 0;
            if (FAILED(device_->CreateTexture2D(&sd, nullptr, &bgraStagingTex_))) {
                return;
            }
            stagingW_ = static_cast<int>(td.Width);
            stagingH_ = static_cast<int>(td.Height);
        }

        context_->CopyResource(bgraStagingTex_.Get(), srcTex);
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (SUCCEEDED(context_->Map(bgraStagingTex_.Get(), 0, D3D11_MAP_READ, 0, &mapped))) {
            ConvertBgraToNv12Scaled(
                static_cast<const uint8_t*>(mapped.pData),
                stagingW_,
                stagingH_,
                static_cast<int>(mapped.RowPitch),
                false,
                lastNv12_.data(),
                dstWidth_,
                dstHeight_
            );
            context_->Unmap(bgraStagingTex_.Get(), 0);
        }
    }

    bool InitGdiFallback(std::string& errOut) {
        ShutdownGdi();
        if (monitorRect_.right <= monitorRect_.left) {
            monitorRect_.left = GetSystemMetrics(SM_XVIRTUALSCREEN);
            monitorRect_.top = GetSystemMetrics(SM_YVIRTUALSCREEN);
            monitorRect_.right = monitorRect_.left + GetSystemMetrics(SM_CXSCREEN);
            monitorRect_.bottom = monitorRect_.top + GetSystemMetrics(SM_CYSCREEN);
        }
        srcWidth_ = std::max<int>(2, monitorRect_.right - monitorRect_.left);
        srcHeight_ = std::max<int>(2, monitorRect_.bottom - monitorRect_.top);

        screenDC_ = GetDC(nullptr);
        memDC_ = CreateCompatibleDC(screenDC_);
        BITMAPINFO bmi{};
        bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = srcWidth_;
        bmi.bmiHeader.biHeight = -srcHeight_; // top-down
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;
        dib_ = CreateDIBSection(memDC_, &bmi, DIB_RGB_COLORS, &dibBits_, nullptr, 0);
        if (!dib_ || !dibBits_) {
            errOut = "CreateDIBSection fallback failed";
            return false;
        }
        oldBmp_ = SelectObject(memDC_, dib_);
        return true;
    }

    bool CaptureGdiFrame(std::string& errOut) {
        if (!screenDC_ || !memDC_ || !dibBits_) {
            errOut = "GDI capture not initialized";
            return false;
        }
        BitBlt(memDC_, 0, 0, srcWidth_, srcHeight_, screenDC_, monitorRect_.left, monitorRect_.top, SRCCOPY | CAPTUREBLT);
        ConvertBgraToNv12Scaled(
            static_cast<const uint8_t*>(dibBits_),
            srcWidth_,
            srcHeight_,
            srcWidth_ * 4,
            false,
            lastNv12_.data(),
            dstWidth_,
            dstHeight_
        );
        return true;
    }

    void ShutdownDxgi() {
        duplication_.Reset();
        vpOutputView_.Reset();
        nv12StagingTex_.Reset();
        nv12GpuTex_.Reset();
        bgraStagingTex_.Reset();
        vp_.Reset();
        vpEnum_.Reset();
        videoContext_.Reset();
        videoDevice_.Reset();
        context_.Reset();
        device_.Reset();
        useGpuVp_ = false;
    }

    void ShutdownGdi() {
        if (memDC_ && oldBmp_) SelectObject(memDC_, oldBmp_);
        if (dib_) DeleteObject(dib_);
        if (memDC_) DeleteDC(memDC_);
        if (screenDC_) ReleaseDC(nullptr, screenDC_);
        oldBmp_ = nullptr;
        dib_ = nullptr;
        dibBits_ = nullptr;
        memDC_ = nullptr;
        screenDC_ = nullptr;
    }

    AstraStreamConfig cfg_{};
    bool useDxgi_ = false;
    bool useGpuVp_ = false;
    int srcWidth_ = 1920;
    int srcHeight_ = 1080;
    int dstWidth_ = 1920;
    int dstHeight_ = 1080;
    int stagingW_ = 0;
    int stagingH_ = 0;
    RECT monitorRect_{};

    ComPtr<ID3D11Device> device_;
    ComPtr<ID3D11DeviceContext> context_;
    ComPtr<IDXGIOutputDuplication> duplication_;
    ComPtr<ID3D11VideoDevice> videoDevice_;
    ComPtr<ID3D11VideoContext> videoContext_;
    ComPtr<ID3D11VideoProcessorEnumerator> vpEnum_;
    ComPtr<ID3D11VideoProcessor> vp_;
    ComPtr<ID3D11VideoProcessorOutputView> vpOutputView_;
    ComPtr<ID3D11Texture2D> nv12GpuTex_;
    ComPtr<ID3D11Texture2D> nv12StagingTex_;
    ComPtr<ID3D11Texture2D> bgraStagingTex_;

    HDC screenDC_ = nullptr;
    HDC memDC_ = nullptr;
    HBITMAP dib_ = nullptr;
    HGDIOBJ oldBmp_ = nullptr;
    void* dibBits_ = nullptr;

    std::vector<uint8_t> lastNv12_;
};

// ============================================================================
// Single-Window Capturer: PrintWindow (PW_RENDERFULLCONTENT) -> NV12
// ============================================================================
class WindowCapturer final : public ScreenCapturer {
public:
    bool Initialize(const AstraStreamConfig& cfg, std::string& errOut) override {
        hwnd_ = reinterpret_cast<HWND>(cfg.hwnd);
        if (!hwnd_ || !IsWindow(hwnd_)) {
            errOut = "Invalid window handle";
            return false;
        }
        dstWidth_ = (cfg.targetWidth > 0 ? cfg.targetWidth : 1920) & ~1;
        dstHeight_ = (cfg.targetHeight > 0 ? cfg.targetHeight : 1080) & ~1;
        lastNv12_.assign(static_cast<size_t>(dstWidth_) * static_cast<size_t>(dstHeight_) * 3 / 2, 128);
        std::memset(lastNv12_.data(), 16, static_cast<size_t>(dstWidth_) * static_cast<size_t>(dstHeight_));
        return true;
    }

    bool CaptureNv12(Nv12Frame& outFrame, int /*timeoutMs*/, std::string& errOut) override {
        if (!IsWindow(hwnd_)) {
            errOut = "Target window was closed";
            return false;
        }
        RECT rc{};
        if (!GetWindowRect(hwnd_, &rc)) {
            errOut = "GetWindowRect failed";
            return false;
        }
        int w = rc.right - rc.left;
        int h = rc.bottom - rc.top;
        if (w <= 16 || h <= 16) {
            // Minimized — keep emitting last frame gracefully
            outFrame.width = dstWidth_;
            outFrame.height = dstHeight_;
            outFrame.data = lastNv12_;
            return true;
        }

        if (w != capW_ || h != capH_) {
            ReleaseSurface();
            HDC wdc = GetWindowDC(hwnd_);
            memDC_ = CreateCompatibleDC(wdc);
            BITMAPINFO bmi{};
            bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
            bmi.bmiHeader.biWidth = w;
            bmi.bmiHeader.biHeight = -h;
            bmi.bmiHeader.biPlanes = 1;
            bmi.bmiHeader.biBitCount = 32;
            bmi.bmiHeader.biCompression = BI_RGB;
            dib_ = CreateDIBSection(memDC_, &bmi, DIB_RGB_COLORS, &dibBits_, nullptr, 0);
            oldBmp_ = SelectObject(memDC_, dib_);
            ReleaseDC(hwnd_, wdc);
            capW_ = w;
            capH_ = h;
        }

        // PW_RENDERFULLCONTENT (0x2) captures DWM/DirectComposition/Chrome/Electron windows cleanly!
        BOOL ok = PrintWindow(hwnd_, memDC_, 0x00000002);
        if (!ok) {
            HDC wdc = GetWindowDC(hwnd_);
            BitBlt(memDC_, 0, 0, capW_, capH_, wdc, 0, 0, SRCCOPY);
            ReleaseDC(hwnd_, wdc);
        }

        ConvertBgraToNv12Scaled(
            static_cast<const uint8_t*>(dibBits_),
            capW_,
            capH_,
            capW_ * 4,
            false,
            lastNv12_.data(),
            dstWidth_,
            dstHeight_
        );

        outFrame.width = dstWidth_;
        outFrame.height = dstHeight_;
        outFrame.data = lastNv12_;
        return true;
    }

    void Shutdown() override {
        ReleaseSurface();
    }

private:
    void ReleaseSurface() {
        if (memDC_ && oldBmp_) SelectObject(memDC_, oldBmp_);
        if (dib_) DeleteObject(dib_);
        if (memDC_) DeleteDC(memDC_);
        oldBmp_ = nullptr;
        dib_ = nullptr;
        dibBits_ = nullptr;
        memDC_ = nullptr;
        capW_ = 0;
        capH_ = 0;
    }

    HWND hwnd_ = nullptr;
    HDC memDC_ = nullptr;
    HBITMAP dib_ = nullptr;
    HGDIOBJ oldBmp_ = nullptr;
    void* dibBits_ = nullptr;
    int capW_ = 0;
    int capH_ = 0;
    int dstWidth_ = 1920;
    int dstHeight_ = 1080;
    std::vector<uint8_t> lastNv12_;
};

} // namespace

std::unique_ptr<ScreenCapturer> CreateScreenCapturer(const AstraStreamConfig& cfg) {
    if (cfg.sourceKind == ASTRA_SOURCE_WINDOW && cfg.hwnd != 0) {
        return std::make_unique<WindowCapturer>();
    }
    return std::make_unique<DxgiMonitorCapturer>();
}

} // namespace astracast
