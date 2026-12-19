#include "internal.h"

#include <windows.h>
#include <objbase.h>
#include <strmif.h>
#include <codecapi.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <wrl/client.h>

#include <algorithm>
#include <chrono>
#include <cstring>
#include <string>
#include <vector>

using Microsoft::WRL::ComPtr;

namespace astracast {

namespace {

bool AnnexBContainsNalType(const uint8_t* data, size_t len, uint8_t targetType) {
    for (size_t i = 0; i + 4 < len; ++i) {
        if (data[i] == 0 && data[i + 1] == 0) {
            size_t nalIdx = 0;
            if (data[i + 2] == 1) {
                nalIdx = i + 3;
            } else if (data[i + 2] == 0 && data[i + 3] == 1 && i + 4 < len) {
                nalIdx = i + 4;
            }
            if (nalIdx > 0 && nalIdx < len) {
                uint8_t nalType = data[nalIdx] & 0x1F;
                if (nalType == targetType) return true;
                i = nalIdx;
            }
        }
    }
    return false;
}

ComPtr<ID3D11Device> CreateHardwareEncodeD3DDevice() {
    ComPtr<IDXGIFactory1> factory;
    if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return nullptr;

    ComPtr<IDXGIAdapter1> bestAdapter;
    for (UINT i = 0;; ++i) {
        ComPtr<IDXGIAdapter1> ad;
        if (factory->EnumAdapters1(i, &ad) == DXGI_ERROR_NOT_FOUND) break;
        DXGI_ADAPTER_DESC1 desc{};
        ad->GetDesc1(&desc);
        if (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) continue;
        // Prefer NVIDIA / discrete GPU with largest dedicated video memory
        if (!bestAdapter) {
            bestAdapter = ad;
        } else {
            DXGI_ADAPTER_DESC1 curDesc{};
            bestAdapter->GetDesc1(&curDesc);
            if (desc.VendorId == 0x10DE || desc.DedicatedVideoMemory > curDesc.DedicatedVideoMemory) {
                bestAdapter = ad;
            }
        }
    }

    const D3D_FEATURE_LEVEL levels[] = { D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0 };
    ComPtr<ID3D11Device> dev;
    UINT flags = D3D11_CREATE_DEVICE_VIDEO_SUPPORT | D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    HRESULT hr = D3D11CreateDevice(
        bestAdapter.Get(),
        bestAdapter ? D3D_DRIVER_TYPE_UNKNOWN : D3D_DRIVER_TYPE_HARDWARE,
        nullptr,
        flags,
        levels,
        static_cast<UINT>(std::size(levels)),
        D3D11_SDK_VERSION,
        &dev,
        nullptr,
        nullptr
    );
    if (FAILED(hr)) return nullptr;

    ComPtr<ID3D10Multithread> mt;
    if (SUCCEEDED(dev.As(&mt))) {
        mt->SetMultithreadProtected(TRUE);
    }
    return dev;
}

} // namespace

struct H264MftEncoder::Impl {
    bool mfStarted = false;
    bool isAsync = false;
    int width = 1920;
    int height = 1080;
    int fps = 60;
    int64_t frameDurationHns = 166667;
    std::atomic<bool> pendingKeyframe{ false };
    std::atomic<int> pendingBitrateKbps{ 0 };

    ComPtr<ID3D11Device> d3dDevice;
    ComPtr<IMFDXGIDeviceManager> dxgiMgr;
    ComPtr<IMFTransform> mft;
    ComPtr<IMFMediaEventGenerator> eventGen;
    ComPtr<ICodecAPI> codecApi;
    DWORD inputStreamId = 0;
    DWORD outputStreamId = 0;
    bool mftProvidesSamples = false;
    DWORD outputBufSize = 2 * 1024 * 1024;
    int pendingNeedInputs = 0;

    bool TryActivateEncoder(bool hardware, std::string& nameOut, std::string& errOut) {
        MFT_REGISTER_TYPE_INFO inInfo{ MFMediaType_Video, MFVideoFormat_NV12 };
        MFT_REGISTER_TYPE_INFO outInfo{ MFMediaType_Video, MFVideoFormat_H264 };

        UINT32 flags = MFT_ENUM_FLAG_SORTANDFILTER |
            (hardware ? (MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_ASYNCMFT) : (MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_LOCALMFT));

        IMFActivate** activates = nullptr;
        UINT32 count = 0;
        HRESULT hr = MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, flags, &inInfo, &outInfo, &activates, &count);
        if (FAILED(hr) || count == 0) {
            errOut = hardware ? "No hardware H.264 MFT found" : "No software H.264 MFT found";
            return false;
        }

        bool success = false;
        for (UINT32 i = 0; i < count; ++i) {
            WCHAR* friendly = nullptr;
            UINT32 friendlyLen = 0;
            std::string candidateName = hardware ? "Hardware H.264 MFT" : "Software H.264 MFT";
            if (SUCCEEDED(activates[i]->GetAllocatedString(MFT_FRIENDLY_NAME_Attribute, &friendly, &friendlyLen)) && friendly) {
                candidateName = WideToUtf8(friendly);
                CoTaskMemFree(friendly);
            }

            ComPtr<IMFTransform> candidate;
            if (FAILED(activates[i]->ActivateObject(IID_PPV_ARGS(&candidate)))) {
                continue;
            }

            if (ConfigureMft(candidate, hardware, errOut)) {
                mft = candidate;
                nameOut = candidateName;
                success = true;
                break;
            } else {
                activates[i]->ShutdownObject();
            }
        }

        for (UINT32 i = 0; i < count; ++i) {
            activates[i]->Release();
        }
        CoTaskMemFree(activates);
        return success;
    }

    bool ConfigureMft(const ComPtr<IMFTransform>& candidate, bool hardware, std::string& errOut) {
        isAsync = false;
        eventGen.Reset();
        codecApi.Reset();
        dxgiMgr.Reset();
        d3dDevice.Reset();

        // Check and unlock Async MFT (required for NVENC / QSV / AMF hardware MFTs)
        ComPtr<IMFAttributes> attrs;
        if (SUCCEEDED(candidate->GetAttributes(&attrs)) && attrs) {
            UINT32 asyncVal = 0;
            if (SUCCEEDED(attrs->GetUINT32(MF_TRANSFORM_ASYNC, &asyncVal)) && asyncVal != 0) {
                if (FAILED(attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE))) {
                    errOut = "Failed to unlock Async MFT";
                    return false;
                }
                isAsync = true;
                if (FAILED(candidate.As(&eventGen))) {
                    errOut = "Async MFT missing IMFMediaEventGenerator";
                    return false;
                }
            }

            // Attach D3D11 DXGI Device Manager for hardware MFTs if supported
            UINT32 d3dAware = 0;
            if (hardware && SUCCEEDED(attrs->GetUINT32(MF_SA_D3D11_AWARE, &d3dAware)) && d3dAware != 0) {
                d3dDevice = CreateHardwareEncodeD3DDevice();
                if (d3dDevice) {
                    UINT resetToken = 0;
                    if (SUCCEEDED(MFCreateDXGIDeviceManager(&resetToken, &dxgiMgr))) {
                        if (SUCCEEDED(dxgiMgr->ResetDevice(d3dDevice.Get(), resetToken))) {
                            candidate->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, reinterpret_cast<ULONG_PTR>(dxgiMgr.Get()));
                        }
                    }
                }
            }
        }

        // Stream IDs (fallback to 0/0 when E_NOTIMPL)
        DWORD inIds[1]{ 0 }, outIds[1]{ 0 };
        if (SUCCEEDED(candidate->GetStreamIDs(1, inIds, 1, outIds))) {
            inputStreamId = inIds[0];
            outputStreamId = outIds[0];
        } else {
            inputStreamId = 0;
            outputStreamId = 0;
        }

        // Pre-configure ICodecAPI low-latency parameters
        if (SUCCEEDED(candidate.As(&codecApi)) && codecApi) {
            VARIANT v{};
            v.vt = VT_BOOL;
            v.boolVal = VARIANT_TRUE;
            codecApi->SetValue(&CODECAPI_AVLowLatencyMode, &v);

            VARIANT vb{};
            vb.vt = VT_UI4;
            vb.ulVal = 0; // Zero B-frames for minimal latency & WebRTC compatibility
            codecApi->SetValue(&CODECAPI_AVEncMPVDefaultBPictureCount, &vb);

            VARIANT vrc{};
            vrc.vt = VT_UI4;
            vrc.ulVal = eAVEncCommonRateControlMode_CBR;
            codecApi->SetValue(&CODECAPI_AVEncCommonRateControlMode, &vrc);

            VARIANT vgop{};
            vgop.vt = VT_UI4;
            vgop.ulVal = static_cast<ULONG>(fps * 2);
            codecApi->SetValue(&CODECAPI_AVEncMPVGOPSize, &vgop);

            VARIANT vqvs{};
            vqvs.vt = VT_UI4;
            vqvs.ulVal = 33; // Favor speed/low-latency while retaining crisp clarity
            codecApi->SetValue(&CODECAPI_AVEncCommonQualityVsSpeed, &vqvs);
        }

        // 1. Set Output Type (H.264) FIRST
        ComPtr<IMFMediaType> outType;
        if (FAILED(MFCreateMediaType(&outType))) return false;
        outType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
        outType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
        outType->SetUINT32(MF_MT_AVG_BITRATE, static_cast<UINT32>(pendingBitrateKbps.load() * 1000));
        outType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
        MFSetAttributeSize(outType.Get(), MF_MT_FRAME_SIZE, static_cast<UINT32>(width), static_cast<UINT32>(height));
        MFSetAttributeRatio(outType.Get(), MF_MT_FRAME_RATE, static_cast<UINT32>(fps), 1);
        MFSetAttributeRatio(outType.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
        outType->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Base);
        outType->SetUINT32(MF_MT_MPEG2_LEVEL, eAVEncH264VLevel4_2);

        HRESULT hr = candidate->SetOutputType(outputStreamId, outType.Get(), 0);
        if (FAILED(hr)) {
            // Retry with Main profile if Base+L4.2 rejected
            outType->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Main);
            hr = candidate->SetOutputType(outputStreamId, outType.Get(), 0);
            if (FAILED(hr)) {
                // Retry without explicit level
                outType->DeleteItem(MF_MT_MPEG2_LEVEL);
                hr = candidate->SetOutputType(outputStreamId, outType.Get(), 0);
                if (FAILED(hr)) {
                    errOut = "SetOutputType(H264) failed";
                    return false;
                }
            }
        }

        // 2. Set Input Type (NV12)
        ComPtr<IMFMediaType> inType;
        if (FAILED(MFCreateMediaType(&inType))) return false;
        inType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
        inType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
        inType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
        MFSetAttributeSize(inType.Get(), MF_MT_FRAME_SIZE, static_cast<UINT32>(width), static_cast<UINT32>(height));
        MFSetAttributeRatio(inType.Get(), MF_MT_FRAME_RATE, static_cast<UINT32>(fps), 1);
        MFSetAttributeRatio(inType.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
        inType->SetUINT32(MF_MT_DEFAULT_STRIDE, static_cast<UINT32>(width));

        hr = candidate->SetInputType(inputStreamId, inType.Get(), 0);
        if (FAILED(hr)) {
            errOut = "SetInputType(NV12) failed";
            return false;
        }

        // Re-apply bitrate via CodecAPI after media types are set
        if (codecApi) {
            VARIANT vbr{};
            vbr.vt = VT_UI4;
            vbr.ulVal = static_cast<ULONG>(pendingBitrateKbps.load() * 1000);
            codecApi->SetValue(&CODECAPI_AVEncCommonMeanBitRate, &vbr);
        }

        MFT_OUTPUT_STREAM_INFO osi{};
        if (SUCCEEDED(candidate->GetOutputStreamInfo(outputStreamId, &osi))) {
            mftProvidesSamples = (osi.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)) != 0;
            if (osi.cbSize > 0) {
                outputBufSize = std::max<DWORD>(osi.cbSize, 1024 * 1024);
            }
        }

        candidate->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
        candidate->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
        pendingNeedInputs = 0;
        return true;
    }

    bool PullOutputSample(std::vector<EncodedPacket>& outPackets) {
        MFT_OUTPUT_DATA_BUFFER odb{};
        odb.dwStreamID = outputStreamId;

        ComPtr<IMFSample> localSample;
        if (!mftProvidesSamples) {
            if (FAILED(MFCreateSample(&localSample))) return false;
            ComPtr<IMFMediaBuffer> buf;
            if (FAILED(MFCreateMemoryBuffer(outputBufSize, &buf))) return false;
            localSample->AddBuffer(buf.Get());
            odb.pSample = localSample.Get();
        }

        DWORD status = 0;
        HRESULT hr = mft->ProcessOutput(0, 1, &odb, &status);
        if (odb.pEvents) {
            odb.pEvents->Release();
            odb.pEvents = nullptr;
        }

        if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
            // Re-accept output media type on stream change
            ComPtr<IMFMediaType> newType;
            if (SUCCEEDED(mft->GetOutputAvailableType(outputStreamId, 0, &newType))) {
                mft->SetOutputType(outputStreamId, newType.Get(), 0);
            }
            return true;
        }
        if (FAILED(hr) || !odb.pSample) {
            return false;
        }

        ComPtr<IMFSample> outSample;
        if (mftProvidesSamples) {
            outSample.Attach(odb.pSample);
        } else {
            outSample = localSample;
        }

        ComPtr<IMFMediaBuffer> contigBuf;
        if (SUCCEEDED(outSample->ConvertToContiguousBuffer(&contigBuf)) && contigBuf) {
            BYTE* ptr = nullptr;
            DWORD curLen = 0;
            if (SUCCEEDED(contigBuf->Lock(&ptr, nullptr, &curLen)) && ptr && curLen > 0) {
                EncodedPacket pkt;
                pkt.data.assign(ptr, ptr + curLen);
                pkt.durationUs = static_cast<uint32_t>(std::max<int64_t>(1000, frameDurationHns / 10));

                UINT32 cleanPoint = 0;
                outSample->GetUINT32(MFSampleExtension_CleanPoint, &cleanPoint);
                pkt.isKeyframe = (cleanPoint != 0) || AnnexBContainsNalType(ptr, curLen, 5);
                pkt.isConfig = AnnexBContainsNalType(ptr, curLen, 7);

                outPackets.push_back(std::move(pkt));
                contigBuf->Unlock();
            }
        }
        return true;
    }
};

H264MftEncoder::H264MftEncoder() : impl_(std::make_unique<Impl>()) {}
H264MftEncoder::~H264MftEncoder() { Shutdown(); }

bool H264MftEncoder::Initialize(int width, int height, int fps, int bitrateKbps, bool preferHardware, std::string& errOut) {
    Shutdown();
    if (FAILED(MFStartup(MF_VERSION))) {
        errOut = "MFStartup failed";
        return false;
    }
    impl_->mfStarted = true;
    impl_->width = width & ~1;
    impl_->height = height & ~1;
    impl_->fps = std::clamp(fps, 10, 120);
    impl_->frameDurationHns = 10000000LL / impl_->fps;
    impl_->pendingBitrateKbps.store(std::clamp(bitrateKbps, 500, 50000));

    if (preferHardware) {
        std::string hwErr;
        if (impl_->TryActivateEncoder(true, encoderName_, hwErr)) {
            isHardware_ = true;
            return true;
        }
    }

    if (impl_->TryActivateEncoder(false, encoderName_, errOut)) {
        isHardware_ = false;
        return true;
    }

    Shutdown();
    return false;
}

bool H264MftEncoder::Encode(const Nv12Frame& frame, std::vector<EncodedPacket>& outPackets, double& encodeMsOut, std::string& errOut) {
    outPackets.clear();
    if (!impl_->mft) {
        errOut = "Encoder not initialized";
        return false;
    }

    auto t0 = std::chrono::steady_clock::now();

    // Apply dynamic bitrate update if requested
    int newBr = impl_->pendingBitrateKbps.exchange(0);
    if (newBr > 0 && impl_->codecApi) {
        VARIANT v{};
        v.vt = VT_UI4;
        v.ulVal = static_cast<ULONG>(newBr * 1000);
        impl_->codecApi->SetValue(&CODECAPI_AVEncCommonMeanBitRate, &v);
    }

    // Force IDR keyframe if requested (e.g. new viewer subscribed in SFU)
    if (impl_->pendingKeyframe.exchange(false) && impl_->codecApi) {
        VARIANT v{};
        v.vt = VT_UI4;
        v.ulVal = 1;
        impl_->codecApi->SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &v);
    }

    // Create NV12 input IMFSample
    ComPtr<IMFSample> inSample;
    if (FAILED(MFCreateSample(&inSample))) {
        errOut = "MFCreateSample failed";
        return false;
    }
    ComPtr<IMFMediaBuffer> inBuf;
    DWORD bufBytes = static_cast<DWORD>(frame.data.size());
    if (FAILED(MFCreateMemoryBuffer(bufBytes, &inBuf))) {
        errOut = "MFCreateMemoryBuffer failed";
        return false;
    }
    BYTE* dst = nullptr;
    if (SUCCEEDED(inBuf->Lock(&dst, nullptr, nullptr))) {
        std::memcpy(dst, frame.data.data(), bufBytes);
        inBuf->Unlock();
        inBuf->SetCurrentLength(bufBytes);
    }
    inSample->AddBuffer(inBuf.Get());
    inSample->SetSampleTime(frame.timestampHns);
    inSample->SetSampleDuration(impl_->frameDurationHns);

    if (impl_->isAsync) {
        // Pump Async MFT events until it asks for input, draining any pending outputs first
        int safety = 0;
        while (impl_->pendingNeedInputs <= 0 && safety++ < 64) {
            ComPtr<IMFMediaEvent> ev;
            HRESULT hr = impl_->eventGen->GetEvent(0, &ev);
            if (FAILED(hr) || !ev) {
                errOut = "Async MFT GetEvent failed";
                return false;
            }
            MediaEventType met = MEUnknown;
            ev->GetType(&met);
            if (met == METransformNeedInput) {
                impl_->pendingNeedInputs++;
            } else if (met == METransformHaveOutput) {
                impl_->PullOutputSample(outPackets);
            }
        }

        if (impl_->pendingNeedInputs > 0) {
            HRESULT hr = impl_->mft->ProcessInput(impl_->inputStreamId, inSample.Get(), 0);
            if (FAILED(hr)) {
                errOut = "Async ProcessInput failed";
                return false;
            }
            impl_->pendingNeedInputs--;
        }

        // Drain any immediately ready output events without blocking
        for (int drain = 0; drain < 8; ++drain) {
            ComPtr<IMFMediaEvent> ev;
            HRESULT hr = impl_->eventGen->GetEvent(MF_EVENT_FLAG_NO_WAIT, &ev);
            if (hr == MF_E_NO_EVENTS_AVAILABLE || FAILED(hr) || !ev) {
                break;
            }
            MediaEventType met = MEUnknown;
            ev->GetType(&met);
            if (met == METransformHaveOutput) {
                impl_->PullOutputSample(outPackets);
            } else if (met == METransformNeedInput) {
                impl_->pendingNeedInputs++;
            }
        }
    } else {
        // Synchronous MFT path
        HRESULT hr = impl_->mft->ProcessInput(impl_->inputStreamId, inSample.Get(), 0);
        if (FAILED(hr)) {
            errOut = "Sync ProcessInput failed";
            return false;
        }
        while (impl_->PullOutputSample(outPackets)) {
        }
    }

    auto t1 = std::chrono::steady_clock::now();
    encodeMsOut = std::chrono::duration<double, std::milli>(t1 - t0).count();
    return true;
}

void H264MftEncoder::RequestKeyframe() {
    impl_->pendingKeyframe.store(true);
}

void H264MftEncoder::SetBitrateKbps(int bitrateKbps) {
    impl_->pendingBitrateKbps.store(std::clamp(bitrateKbps, 500, 50000));
}

void H264MftEncoder::Shutdown() {
    if (impl_->mft) {
        impl_->mft->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
        impl_->mft->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    }
    impl_->codecApi.Reset();
    impl_->eventGen.Reset();
    impl_->mft.Reset();
    impl_->dxgiMgr.Reset();
    impl_->d3dDevice.Reset();
    if (impl_->mfStarted) {
        MFShutdown();
        impl_->mfStarted = false;
    }
}

} // namespace astracast
