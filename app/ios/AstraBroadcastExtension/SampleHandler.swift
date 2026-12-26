import AudioToolbox
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ReplayKit
import UserNotifications
import VideoToolbox

private struct NoticePayload: Decodable {
  let id: String?
  let title: String
  let body: String
}

private struct BroadcastConfig: Decodable {
  let host: String
  let port: Int
  let token: String
  let width: Int
  let height: Int
  let fps: Int
  let bitrateKbps: Int
  let captureAudio: Bool?
}

/// Low-memory (<2 MB) ReplayKit `.audioApp` -> 48kHz Stereo 16-bit LE PCM -> Opus encoder.
/// Handles arbitrary ReplayKit ASBD layouts (Big-Endian Int16, Little-Endian Float32, 44.1/48kHz, mono/stereo).
/// Falls back cleanly to raw 3840-byte PCM16 frames (`codecId=3`) if AudioToolbox Opus is unavailable.
private final class ReplayKitOpusEncoder {
  private let targetSampleRate: Double = 48000.0
  private let targetChannels: UInt32 = 2
  private let frameSamples: Int = 960 // 20ms at 48kHz
  private let frameBytes: Int = 960 * 2 * 2 // 3840 bytes (Int16 stereo)
  private let maxPcmBufferBytes: Int = 64 * 1024 // strict extension RAM guard

  private var pcmConverter: AudioConverterRef?
  private var opusConverter: AudioConverterRef?
  private var lastInputASBD = AudioStreamBasicDescription()
  private var hasInputASBD = false
  private var pcmAccumulator = Data()
  private var opusOutCapacity: Int = 4096

  private final class PullBufferState {
    var data: Data
    var offset: Int = 0
    let bytesPerPacket: UInt32
    let channels: UInt32
    let isNonInterleaved: Bool
    var channelSlices: [Data]

    init(data: Data, bytesPerPacket: UInt32, channels: UInt32, isNonInterleaved: Bool) {
      self.data = data
      self.bytesPerPacket = max(1, bytesPerPacket)
      self.channels = max(1, channels)
      self.isNonInterleaved = isNonInterleaved
      self.channelSlices = []
      if isNonInterleaved && channels > 1 && data.count >= Int(channels) {
        let chLen = data.count / Int(channels)
        for c in 0..<Int(channels) {
          let start = c * chLen
          self.channelSlices.append(data.subdata(in: start..<(start + chLen)))
        }
      }
    }
  }

  private func makeTargetPcmASBD() -> AudioStreamBasicDescription {
    return AudioStreamBasicDescription(
      mSampleRate: targetSampleRate,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 4,
      mFramesPerPacket: 1,
      mBytesPerFrame: 4,
      mChannelsPerFrame: targetChannels,
      mBitsPerChannel: 16,
      mReserved: 0
    )
  }

  private func sameInputASBD(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
    return a.mSampleRate == b.mSampleRate &&
      a.mFormatID == b.mFormatID &&
      a.mFormatFlags == b.mFormatFlags &&
      a.mBytesPerPacket == b.mBytesPerPacket &&
      a.mBytesPerFrame == b.mBytesPerFrame &&
      a.mChannelsPerFrame == b.mChannelsPerFrame &&
      a.mBitsPerChannel == b.mBitsPerChannel
  }

  private func ensureConverters(for srcASBD: AudioStreamBasicDescription) -> Bool {
    var src = srcASBD
    if src.mFormatID != kAudioFormatLinearPCM { return false }
    if pcmConverter == nil || !hasInputASBD || !sameInputASBD(lastInputASBD, src) {
      if let old = pcmConverter {
        AudioConverterDispose(old)
        pcmConverter = nil
      }
      var dst = makeTargetPcmASBD()
      var created: AudioConverterRef?
      let s = AudioConverterNew(&src, &dst, &created)
      guard s == noErr, let conv = created else { return false }
      pcmConverter = conv
      lastInputASBD = src
      hasInputASBD = true
    }

    if opusConverter == nil {
      var pcmIn = makeTargetPcmASBD()
      var opusOut = AudioStreamBasicDescription(
        mSampleRate: targetSampleRate,
        mFormatID: kAudioFormatOpus,
        mFormatFlags: 0,
        mBytesPerPacket: 0,
        mFramesPerPacket: UInt32(frameSamples),
        mBytesPerFrame: 0,
        mChannelsPerFrame: targetChannels,
        mBitsPerChannel: 0,
        mReserved: 0
      )
      var created: AudioConverterRef?
      if AudioConverterNew(&pcmIn, &opusOut, &created) == noErr, let conv = created {
        var bitrate: UInt32 = 96000
        AudioConverterSetProperty(
          conv,
          kAudioConverterEncodeBitRate,
          UInt32(MemoryLayout<UInt32>.size),
          &bitrate
        )
        var maxPkt: UInt32 = 0
        var propSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioConverterGetProperty(
          conv,
          kAudioConverterPropertyMaximumOutputPacketSize,
          &propSize,
          &maxPkt
        ) == noErr && maxPkt > 0 {
          opusOutCapacity = Int(max(4096, maxPkt))
        }
        opusConverter = conv
      }
    }
    return true
  }

  /// Processes one ReplayKit `.audioApp` sample buffer and returns encoded packets `(codecId, data)`.
  func process(_ sampleBuffer: CMSampleBuffer) -> [(codecId: UInt8, payload: Data)] {
    guard let fmtDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
          let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmtDesc) else {
      return []
    }
    let srcASBD = asbdPtr.pointee
    guard ensureConverters(for: srcASBD), let pcmConv = pcmConverter else { return [] }

    guard let blockBuf = CMSampleBufferGetDataBuffer(sampleBuffer) else { return [] }
    let totalLen = CMBlockBufferGetDataLength(blockBuf)
    guard totalLen > 0 && totalLen <= 1024 * 1024 else { return [] }

    var rawData = Data(count: totalLen)
    let copyStatus = rawData.withUnsafeMutableBytes { rawPtr -> OSStatus in
      guard let base = rawPtr.baseAddress else { return -1 }
      return CMBlockBufferCopyDataBytes(blockBuf, atOffset: 0, dataLength: totalLen, destination: base)
    }
    guard copyStatus == kCMBlockBufferNoErr else { return [] }

    let isNonInterleaved = (srcASBD.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
    let numSamplesIn = CMSampleBufferGetNumSamples(sampleBuffer)
    let bytesPerPkt = max(1, srcASBD.mBytesPerPacket > 0 ? srcASBD.mBytesPerPacket : (srcASBD.mBitsPerChannel / 8) * (isNonInterleaved ? 1 : max(1, srcASBD.mChannelsPerFrame)))

    let pullState = PullBufferState(
      data: rawData,
      bytesPerPacket: bytesPerPkt,
      channels: srcASBD.mChannelsPerFrame,
      isNonInterleaved: isNonInterleaved
    )

    let outFramesEst = max(256, Int(ceil(Double(max(1, numSamplesIn)) * (targetSampleRate / max(8000.0, srcASBD.mSampleRate)))) + 64)
    let outBytesCap = outFramesEst * 4
    var pcmChunk = Data(count: outBytesCap)
    var ioOutPackets = UInt32(outFramesEst)

    let pcmProc: AudioConverterComplexInputDataProc = { _, ioNumberDataPackets, ioData, _, inUserData in
      guard let ptr = inUserData else {
        ioNumberDataPackets.pointee = 0
        return noErr
      }
      let st = Unmanaged<PullBufferState>.fromOpaque(ptr).takeUnretainedValue()
      let availBytes: Int
      if st.isNonInterleaved && !st.channelSlices.isEmpty {
        availBytes = st.channelSlices[0].count - st.offset
      } else {
        availBytes = st.data.count - st.offset
      }
      let availPkts = UInt32(max(0, availBytes) / Int(st.bytesPerPacket))
      if availPkts == 0 {
        ioNumberDataPackets.pointee = 0
        return noErr
      }
      let toGive = min(ioNumberDataPackets.pointee, availPkts)
      let bytesToGive = Int(toGive) * Int(st.bytesPerPacket)
      if st.isNonInterleaved && !st.channelSlices.isEmpty {
        let abl = UnsafeMutableAudioBufferListPointer(ioData)
        for c in 0..<min(abl.count, st.channelSlices.count) {
          st.channelSlices[c].withUnsafeBytes { buf in
            abl[c].mNumberChannels = 1
            abl[c].mDataByteSize = UInt32(bytesToGive)
            abl[c].mData = buf.baseAddress.map { UnsafeMutableRawPointer(mutating: $0.advanced(by: st.offset)) }
          }
        }
      } else {
        st.data.withUnsafeBytes { buf in
          ioData.pointee.mNumberBuffers = 1
          ioData.pointee.mBuffers.mNumberChannels = st.channels
          ioData.pointee.mBuffers.mDataByteSize = UInt32(bytesToGive)
          ioData.pointee.mBuffers.mData = buf.baseAddress.map { UnsafeMutableRawPointer(mutating: $0.advanced(by: st.offset)) }
        }
      }
      st.offset += bytesToGive
      ioNumberDataPackets.pointee = toGive
      return noErr
    }

    let userPtr = Unmanaged.passUnretained(pullState).toOpaque()
    var gotPcmBytes = 0
    let status = pcmChunk.withUnsafeMutableBytes { outPtr -> OSStatus in
      var outABL = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(
          mNumberChannels: targetChannels,
          mDataByteSize: UInt32(outBytesCap),
          mData: outPtr.baseAddress
        )
      )
      let s = AudioConverterFillComplexBuffer(
        pcmConv,
        pcmProc,
        userPtr,
        &ioOutPackets,
        &outABL,
        nil
      )
      gotPcmBytes = Int(ioOutPackets) * 4
      return s
    }

    if (status == noErr || gotPcmBytes > 0) && gotPcmBytes > 0 {
      pcmAccumulator.append(pcmChunk.prefix(gotPcmBytes))
      if pcmAccumulator.count > maxPcmBufferBytes {
        let drop = pcmAccumulator.count - maxPcmBufferBytes
        pcmAccumulator.removeSubrange(0..<drop)
      }
    }

    var results: [(codecId: UInt8, payload: Data)] = []
    while pcmAccumulator.count >= frameBytes {
      let frameData = Data(pcmAccumulator.prefix(frameBytes))
      pcmAccumulator.removeSubrange(0..<frameBytes)
      if let opusPkt = encodeOpusFrame(frameData) {
        results.append((2, opusPkt)) // CodecOpus = 2
      } else {
        results.append((3, frameData)) // CodecPCM16 = 3 (server transcodes via pure-Go Opus)
      }
    }
    return results
  }

  private func encodeOpusFrame(_ pcmFrame: Data) -> Data? {
    guard let conv = opusConverter else { return nil }
    let pull = PullBufferState(data: pcmFrame, bytesPerPacket: 4, channels: targetChannels, isNonInterleaved: false)
    let userPtr = Unmanaged.passUnretained(pull).toOpaque()

    let inProc: AudioConverterComplexInputDataProc = { _, ioNumberDataPackets, ioData, _, inUserData in
      guard let ptr = inUserData else {
        ioNumberDataPackets.pointee = 0
        return noErr
      }
      let st = Unmanaged<PullBufferState>.fromOpaque(ptr).takeUnretainedValue()
      let rem = st.data.count - st.offset
      let avail = UInt32(max(0, rem) / 4)
      if avail == 0 {
        ioNumberDataPackets.pointee = 0
        return noErr
      }
      let give = min(ioNumberDataPackets.pointee, avail)
      let bytes = Int(give) * 4
      st.data.withUnsafeBytes { buf in
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers.mNumberChannels = st.channels
        ioData.pointee.mBuffers.mDataByteSize = UInt32(bytes)
        ioData.pointee.mBuffers.mData = buf.baseAddress.map { UnsafeMutableRawPointer(mutating: $0.advanced(by: st.offset)) }
      }
      st.offset += bytes
      ioNumberDataPackets.pointee = give
      return noErr
    }

    var outBuf = Data(count: opusOutCapacity)
    var outPackets: UInt32 = 1
    var pktDesc = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: UInt32(frameSamples), mDataByteSize: 0)
    let status = outBuf.withUnsafeMutableBytes { outPtr -> OSStatus in
      var outABL = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(
          mNumberChannels: targetChannels,
          mDataByteSize: UInt32(opusOutCapacity),
          mData: outPtr.baseAddress
        )
      )
      return AudioConverterFillComplexBuffer(
        conv,
        inProc,
        userPtr,
        &outPackets,
        &outABL,
        &pktDesc
      )
    }

    guard status == noErr, outPackets > 0, pktDesc.mDataByteSize > 0 else {
      return nil
    }
    return Data(outBuf.prefix(Int(pktDesc.mDataByteSize)))
  }

  func invalidate() {
    if let c = pcmConverter {
      AudioConverterDispose(c)
      pcmConverter = nil
    }
    if let c = opusConverter {
      AudioConverterDispose(c)
      opusConverter = nil
    }
    pcmAccumulator.removeAll(keepingCapacity: false)
    hasInputASBD = false
  }

  deinit {
    invalidate()
  }
}

@available(iOS 16.0, *)
private final class HardwarePixelRotator {
  private var session: VTPixelRotationSession?
  private var currentAngle: Int = -1
  private var dstBuffer: CVPixelBuffer?
  private var dstWidth: Int = 0
  private var dstHeight: Int = 0
  private var dstFormat: OSType = 0

  func rotate(_ src: CVPixelBuffer, angle: Int) -> CVPixelBuffer? {
    guard angle == 90 || angle == 180 || angle == 270 else { return src }

    if session == nil {
      var created: VTPixelRotationSession?
      guard VTPixelRotationSessionCreate(kCFAllocatorDefault, &created) == noErr,
            let s = created else {
        return src
      }
      session = s
      currentAngle = -1
    }
    guard let rotSess = session else { return src }

    if currentAngle != angle {
      let rotVal: CFString
      switch angle {
      case 90: rotVal = kVTRotation_CW90
      case 180: rotVal = kVTRotation_180
      default: rotVal = kVTRotation_CCW90
      }
      VTSessionSetProperty(rotSess, key: kVTPixelRotationPropertyKey_Rotation, value: rotVal)
      currentAngle = angle
    }

    let srcW = CVPixelBufferGetWidth(src)
    let srcH = CVPixelBufferGetHeight(src)
    let targetW = (angle == 90 || angle == 270) ? srcH : srcW
    let targetH = (angle == 90 || angle == 270) ? srcW : srcH
    let fmt = CVPixelBufferGetPixelFormatType(src)

    if dstBuffer == nil || dstWidth != targetW || dstHeight != targetH || dstFormat != fmt {
      dstBuffer = nil
      var outBuf: CVPixelBuffer?
      let attrs: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
      ]
      let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        targetW,
        targetH,
        fmt,
        attrs as CFDictionary,
        &outBuf
      )
      guard status == kCVReturnSuccess, let createdBuf = outBuf else {
        return src
      }
      dstBuffer = createdBuf
      dstWidth = targetW
      dstHeight = targetH
      dstFormat = fmt
    }

    guard let dst = dstBuffer else { return src }
    let status = VTPixelRotationSessionRotateImage(rotSess, src, dst)
    return status == noErr ? dst : src
  }

  func invalidate() {
    if let s = session {
      VTPixelRotationSessionInvalidate(s)
      session = nil
    }
    dstBuffer = nil
    dstWidth = 0
    dstHeight = 0
    currentAngle = -1
  }

  deinit {
    invalidate()
  }
}

/// Zero-App-Group, ultra-low-memory (<25 MB) ReplayKit Broadcast Upload Extension for AstraCast.
///
/// 1. Fetches one-time stream config from foreground host app via loopback `127.0.0.1:47891/config`
///    (zero App Group entitlement -> installs cleanly with Free Apple ID sideloading).
/// 2. Hardware-encodes ReplayKit frames via Apple VideoToolbox H.264 (with iOS 16+ hardware
///    VTPixelRotationSession so landscape games render upright on Windows/Android/iOS).
/// 3. Streams Annex-B H.264 frames directly over TCP ("ASTR" 16-byte protocol) to `astracast-core`
///    (ZeroTier / LAN / Cloud Relay), keeping the stream alive even when switching to heavy 3D games.
final class SampleHandler: RPBroadcastSampleHandler {
  private let stopNotificationName = "com.astracast.broadcast.stop"
  private let localConfigHost = "127.0.0.1"
  private let localConfigPort: UInt16 = 47891

  private let pipelineQueue = DispatchQueue(label: "com.astracast.broadcast.pipeline", qos: .userInteractive)
  private let audioQueue = DispatchQueue(label: "com.astracast.broadcast.audio", qos: .userInitiated)
  private let ctrlQueue = DispatchQueue(label: "com.astracast.broadcast.ctrl", qos: .utility)

  private let stateLock = NSLock()
  private let sendLock = NSLock()

  private var config: BroadcastConfig?
  private var socketFD: Int32 = -1
  private var _stopped = false
  private var captureAudioEnabled = true
  private let audioEncoder = ReplayKitOpusEncoder()
  private var recentNoticeKeys: [String: TimeInterval] = [:]

  // VideoToolbox H.264 encoder state (accessed on pipelineQueue)
  private var compressionSession: VTCompressionSession?
  private var encodedWidth: Int32 = 0
  private var encodedHeight: Int32 = 0
  private var currentBitrateKbps: Int = 8000
  private var targetFps: Int = 60
  private var maxLongEdge: Int = 1920
  private var lastPTS: CMTime = .invalid
  private var rotatorBox: AnyObject?

  // Dynamic IDR & backpressure state (protected by stateLock)
  private var forceNextKeyframe = true
  private var inFlightFrames = 0
  private let maxInFlightFrames = 2
  private var lastEncodedUptime: TimeInterval = 0

  override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
    registerStopObserver()

    pipelineQueue.async { [weak self] in
      guard let self = self, !self.isBroadcastStopped() else { return }

      let cfgResult = self.fetchLocalBroadcastConfig()
      switch cfgResult {
      case .failure(.message(let reason)):
        self.failBroadcast("请先在 AstraCast 房间内点击「开启屏幕投映」，再开始直播。（详情：\(reason)）")
        return
      case .success(let cfg):
        self.config = cfg
        self.targetFps = max(15, min(60, cfg.fps))
        self.currentBitrateKbps = max(800, min(20000, cfg.bitrateKbps))
        self.maxLongEdge = max(640, min(1920, max(cfg.width, cfg.height)))
        self.captureAudioEnabled = cfg.captureAudio ?? true

        let connRes = self.connectIngestServer(host: cfg.host, port: cfg.port, token: cfg.token)
        guard connRes.ok else {
          self.failBroadcast("无法连接到 AstraCast 主机推流端口 (\(cfg.host):\(cfg.port)，errno=\(connRes.err))，请确认电脑已启动最新版 AstraCast 且防火墙已放行 7789 端口。")
          return
        }

        self.startControlReader()
      }
    }
  }

  override func broadcastPaused() {}

  override func broadcastResumed() {
    requestKeyframe()
  }

  override func broadcastFinished() {
    unregisterStopObserver()
    markStopped()
    closeSocket()
    pipelineQueue.sync {
      self.teardownEncoder()
      self.teardownRotator()
    }
    audioQueue.sync {
      self.audioEncoder.invalidate()
    }
  }

  override func processSampleBuffer(
    _ sampleBuffer: CMSampleBuffer,
    with sampleBufferType: RPSampleBufferType
  ) {
    if sampleBufferType == .audioApp {
      guard captureAudioEnabled,
            !isBroadcastStopped(),
            currentSocketFD() >= 0,
            CMSampleBufferIsValid(sampleBuffer) else {
        return
      }
      audioQueue.sync {
        autoreleasepool {
          let packets = self.audioEncoder.process(sampleBuffer)
          for pkt in packets {
            if !self.sendAstrFrame(
              payload: pkt.payload,
              flags: 0x04, // FlagAudio
              codecId: pkt.codecId,
              durationUs: 20000
            ) {
              break
            }
          }
        }
      }
      return
    }
    guard sampleBufferType == .video else { return }
    guard CMSampleBufferIsValid(sampleBuffer) else { return }
    guard let srcPixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

    let now = ProcessInfo.processInfo.systemUptime
    stateLock.lock()
    let stopped = _stopped
    let busy = inFlightFrames >= maxInFlightFrames
    let minInterval = targetFps >= 60 ? 0.0135 : (0.85 / Double(max(15, targetFps)))
    let tooSoon = (now - lastEncodedUptime) < minInterval
    if stopped || busy || tooSoon {
      stateLock.unlock()
      return
    }
    inFlightFrames += 1
    lastEncodedUptime = now
    stateLock.unlock()

    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    let orientationNum = CMGetAttachment(
      sampleBuffer,
      key: RPVideoSampleOrientationKey as CFString,
      attachmentModeOut: nil
    ) as? NSNumber
    let orientation = orientationNum.flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up

    // Run synchronously on pipelineQueue so we never retain ReplayKit's small IOSurface pool across callbacks.
    pipelineQueue.sync {
      autoreleasepool {
        if self.isBroadcastStopped() || self.currentSocketFD() < 0 {
          self.decrementInFlight()
          return
        }
        self.encodeAndSendFrame(srcPixelBuffer, orientation: orientation, pts: pts)
      }
    }
  }

  // MARK: - VideoToolbox Hardware H.264 Encoding

  private func encodeAndSendFrame(
    _ srcBuffer: CVPixelBuffer,
    orientation: CGImagePropertyOrientation,
    pts: CMTime
  ) {
    let encodeBuffer = rotateIfNeeded(srcBuffer, orientation: orientation) ?? srcBuffer
    let srcW = CVPixelBufferGetWidth(encodeBuffer)
    let srcH = CVPixelBufferGetHeight(encodeBuffer)
    guard srcW > 0 && srcH > 0 else {
      decrementInFlight()
      return
    }

    let (targetW, targetH) = computeTargetDimensions(srcW: srcW, srcH: srcH, maxEdge: maxLongEdge)
    if compressionSession == nil || encodedWidth != targetW || encodedHeight != targetH {
      if !configureEncoder(width: targetW, height: targetH) {
        decrementInFlight()
        return
      }
    }

    guard let session = compressionSession else {
      decrementInFlight()
      return
    }

    var shouldForceIDR = false
    stateLock.lock()
    if forceNextKeyframe {
      shouldForceIDR = true
      forceNextKeyframe = false
    }
    stateLock.unlock()

    let frameProps: CFDictionary? = shouldForceIDR
      ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue as Any] as CFDictionary)
      : nil

    var durationUs: UInt32 = UInt32(1_000_000 / max(15, targetFps))
    if lastPTS.isValid && pts.isValid {
      let delta = CMTimeGetSeconds(CMTimeSubtract(pts, lastPTS))
      if delta.isFinite && delta > 0.004 && delta < 0.2 {
        durationUs = UInt32(delta * 1_000_000.0)
      }
    }
    if pts.isValid {
      lastPTS = pts
    }

    let encodePts = pts.isValid
      ? pts
      : CMTime(seconds: ProcessInfo.processInfo.systemUptime, preferredTimescale: 90000)

    var infoFlags = VTEncodeInfoFlags()
    let status = VTCompressionSessionEncodeFrame(
      session,
      imageBuffer: encodeBuffer,
      presentationTimeStamp: encodePts,
      duration: CMTime(value: Int64(durationUs), timescale: 1_000_000),
      frameProperties: frameProps,
      infoFlagsOut: &infoFlags,
      outputHandler: { [weak self] status, flags, encodedSample in
        guard let self = self else { return }
        defer { self.decrementInFlight() }
        guard status == noErr,
              !flags.contains(.frameDropped),
              let sample = encodedSample else {
          return
        }
        autoreleasepool {
          self.handleEncodedSample(sample, durationUs: durationUs)
        }
      }
    )

    if status != noErr {
      decrementInFlight()
      if status == kVTInvalidSessionErr {
        teardownEncoder()
      }
    }
  }

  private func computeTargetDimensions(srcW: Int, srcH: Int, maxEdge: Int) -> (Int32, Int32) {
    let longEdge = max(srcW, srcH)
    let scale = longEdge > maxEdge ? (Double(maxEdge) / Double(longEdge)) : 1.0
    var w = Int((Double(srcW) * scale).rounded())
    var h = Int((Double(srcH) * scale).rounded())
    w = max(160, (w / 2) * 2)
    h = max(160, (h / 2) * 2)
    return (Int32(w), Int32(h))
  }

  private func configureEncoder(width: Int32, height: Int32) -> Bool {
    teardownEncoder()

    var session: VTCompressionSession?
    let status = VTCompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      width: width,
      height: height,
      codecType: kCMVideoCodecType_H264,
      encoderSpecification: nil,
      imageBufferAttributes: nil,
      compressedDataAllocator: nil,
      outputCallback: nil,
      refcon: nil,
      compressionSessionOut: &session
    )
    guard status == noErr, let created = session else {
      return false
    }

    VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
    VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
    VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (targetFps * 2) as CFNumber)
    VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 2.0 as CFNumber)
    VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: targetFps as CFNumber)

    applyEncoderBitrate(created, kbps: currentBitrateKbps)
    VTCompressionSessionPrepareToEncodeFrames(created)

    compressionSession = created
    encodedWidth = width
    encodedHeight = height
    requestKeyframe()
    return true
  }

  private func applyEncoderBitrate(_ session: VTCompressionSession, kbps: Int) {
    let clampedKbps = max(500, min(20000, kbps))
    let bps = clampedKbps * 1000
    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bps as CFNumber)
    let peakBytesPerSec = Int(Double(bps) / 8.0 * 1.35)
    let limits: [NSNumber] = [NSNumber(value: peakBytesPerSec), NSNumber(value: 1.0)]
    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
  }

  private func teardownEncoder() {
    if let session = compressionSession {
      VTCompressionSessionInvalidate(session)
      compressionSession = nil
    }
    encodedWidth = 0
    encodedHeight = 0
  }

  private func handleEncodedSample(_ sampleBuffer: CMSampleBuffer, durationUs: UInt32) {
    var isKeyframe = false
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
       let first = attachments.first {
      let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
      isKeyframe = !notSync
    }

    guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

    var nalHeaderLength: Int32 = 4
    var annexB = Data()
    let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

    if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
      var paramCount: Int = 0
      CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        formatDesc,
        parameterSetIndex: 0,
        parameterSetPointerOut: nil,
        parameterSetSizeOut: nil,
        parameterSetCountOut: &paramCount,
        nalUnitHeaderLengthOut: &nalHeaderLength
      )
      for idx in 0..<paramCount {
        var paramPtr: UnsafePointer<UInt8>?
        var paramSize: Int = 0
        let s = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          formatDesc,
          parameterSetIndex: idx,
          parameterSetPointerOut: &paramPtr,
          parameterSetSizeOut: &paramSize,
          parameterSetCountOut: nil,
          nalUnitHeaderLengthOut: nil
        )
        if s == noErr, let ptr = paramPtr, paramSize > 0 {
          annexB.append(contentsOf: startCode)
          annexB.append(ptr, count: paramSize)
        }
      }
    } else if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
      var hdrLen: Int32 = 4
      CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        formatDesc,
        parameterSetIndex: 0,
        parameterSetPointerOut: nil,
        parameterSetSizeOut: nil,
        parameterSetCountOut: nil,
        nalUnitHeaderLengthOut: &hdrLen
      )
      if hdrLen > 0 && hdrLen <= 4 {
        nalHeaderLength = hdrLen
      }
    }

    var totalLength: Int = 0
    var dataPointer: UnsafeMutablePointer<Int8>?
    let blockStatus = CMBlockBufferGetDataPointer(
      dataBuffer,
      atOffset: 0,
      lengthAtOffsetOut: nil,
      totalLengthOut: &totalLength,
      dataPointerOut: &dataPointer
    )
    guard blockStatus == kCMBlockBufferNoErr, let basePtr = dataPointer, totalLength > 0 else {
      return
    }

    let hdrBytes = Int(nalHeaderLength)
    var offset = 0
    while offset + hdrBytes <= totalLength {
      var nalLen: Int = 0
      for b in 0..<hdrBytes {
        let byteVal = UInt8(bitPattern: basePtr[offset + b])
        nalLen = (nalLen << 8) | Int(byteVal)
      }
      offset += hdrBytes
      guard nalLen > 0 && offset + nalLen <= totalLength else { break }
      annexB.append(contentsOf: startCode)
      basePtr.advanced(by: offset).withMemoryRebound(to: UInt8.self, capacity: nalLen) { u8Ptr in
        annexB.append(u8Ptr, count: nalLen)
      }
      offset += nalLen
    }

    guard !annexB.isEmpty else { return }

    if !sendAstrFrame(payload: annexB, isKeyframe: isKeyframe, durationUs: durationUs) {
      failBroadcast("与 AstraCast 主机的推流连接已断开。")
    }
  }

  // MARK: - iOS 16+ Hardware Pixel Rotation

  private func rotateIfNeeded(_ src: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> CVPixelBuffer? {
    // Matches Apple ReplayKit / WebRTC (`FlutterSocketConnectionFrameReader.m`):
    // - .left  -> 90 deg clockwise (kVTRotation_CW90)
    // - .down  -> 180 deg (kVTRotation_180)
    // - .right -> 270 deg clockwise / 90 deg CCW (kVTRotation_CCW90)
    // - .up    -> 0 deg (zero-copy direct encode)
    let angle: Int
    switch orientation {
    case .left, .leftMirrored:
      angle = 90
    case .down, .downMirrored:
      angle = 180
    case .right, .rightMirrored:
      angle = 270
    default:
      angle = 0
    }
    if angle == 0 {
      return src
    }

    if #available(iOS 16.0, *) {
      let rotator: HardwarePixelRotator
      if let existing = rotatorBox as? HardwarePixelRotator {
        rotator = existing
      } else {
        rotator = HardwarePixelRotator()
        rotatorBox = rotator
      }
      return rotator.rotate(src, angle: angle)
    }
    return src
  }

  private func teardownRotator() {
    if #available(iOS 16.0, *), let existing = rotatorBox as? HardwarePixelRotator {
      existing.invalidate()
    }
    rotatorBox = nil
  }

  // MARK: - Loopback Config Handshake (127.0.0.1:47891, Zero App Group)

  private enum ConfigFetchError: Error {
    case message(String)
  }

  private func fetchLocalBroadcastConfig() -> Result<BroadcastConfig, ConfigFetchError> {
    var lastReason = "未连接"
    for _ in 0..<8 {
      if isBroadcastStopped() { return .failure(.message("已停止")) }
      switch fetchLocalBroadcastConfigOnce() {
      case .success(let cfg):
        return .success(cfg)
      case .failure(.message(let reason)):
        lastReason = reason
      }
      Thread.sleep(forTimeInterval: 0.2)
    }
    return .failure(.message(lastReason))
  }

  private func fetchLocalBroadcastConfigOnce() -> Result<BroadcastConfig, ConfigFetchError> {
    let opened = openTcpSocket(host: localConfigHost, port: Int(localConfigPort), timeoutMs: 1200)
    guard opened.fd >= 0 else {
      return .failure(.message("本地握手连接失败 errno=\(opened.err)"))
    }
    let fd = opened.fd
    defer { Darwin.close(fd) }

    // Use HTTP/1.0 so the server never wraps the JSON body in HTTP/1.1 chunked framing.
    let req = "GET /config HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
    guard let reqData = req.data(using: .utf8), writeAll(fd: fd, data: reqData) else {
      return .failure(.message("本地握手发送请求失败"))
    }

    var response = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while true {
      let n = Darwin.recv(fd, &buf, buf.count, 0)
      if n > 0 {
        response.append(buf, count: n)
        if response.count > 65536 { break }
      } else if n < 0 && errno == EINTR {
        continue
      } else {
        break
      }
    }

    guard !response.isEmpty else {
      return .failure(.message("本地握手未收到响应数据"))
    }
    guard let sep = "\r\n\r\n".data(using: .utf8),
          let range = response.range(of: sep) else {
      return .failure(.message("本地握手响应头不完整(len=\(response.count))"))
    }

    let rawBody = response.subdata(in: range.upperBound..<response.endIndex)
    // Defensively extract the exact JSON object between the first '{' and last '}'
    // so even chunked prefixes/trailers or whitespace can never break decoding.
    guard let firstBrace = rawBody.firstIndex(of: 0x7B),
          let lastBrace = rawBody.lastIndex(of: 0x7D),
          firstBrace <= lastBrace else {
      return .failure(.message("未在配置响应中找到 JSON(bodyLen=\(rawBody.count))"))
    }
    let jsonBody = rawBody.subdata(in: firstBrace..<(lastBrace + 1))
    do {
      let cfg = try JSONDecoder().decode(BroadcastConfig.self, from: jsonBody)
      return .success(cfg)
    } catch {
      return .failure(.message("配置 JSON 解析失败"))
    }
  }

  // MARK: - "ASTR" Binary TCP Ingest Protocol

  private func connectIngestServer(host: String, port: Int, token: String) -> (ok: Bool, err: Int32) {
    closeSocket()
    let opened = openTcpSocket(host: host, port: port, timeoutMs: 8000)
    guard opened.fd >= 0 else { return (false, opened.err) }
    let fd = opened.fd

    var noDelay: Int32 = 1
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var sndBuf: Int32 = 1024 * 1024
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndBuf, socklen_t(MemoryLayout<Int32>.size))
    var sndTimeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sndTimeout, socklen_t(MemoryLayout<timeval>.size))

    // Handshake: [2 bytes uint16 LE tokenLen][token bytes]
    let tokenBytes = Array(token.utf8)
    var handshake = Data(capacity: 2 + tokenBytes.count)
    var lenLE = UInt16(tokenBytes.count).littleEndian
    withUnsafeBytes(of: &lenLE) { handshake.append(contentsOf: $0) }
    handshake.append(contentsOf: tokenBytes)

    guard writeAll(fd: fd, data: handshake) else {
      let err = errno
      Darwin.close(fd)
      return (false, err)
    }

    sendLock.lock()
    socketFD = fd
    sendLock.unlock()
    return (true, 0)
  }

  private func sendAstrFrame(
    payload: Data,
    isKeyframe: Bool = false,
    flags: UInt8? = nil,
    codecId: UInt8 = 0,
    durationUs: UInt32
  ) -> Bool {
    let effFlags = flags ?? UInt8(isKeyframe ? 1 : 0)
    var header = Data(count: 16)
    header.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: UInt32(0x41535452).littleEndian, toByteOffset: 0, as: UInt32.self)
      raw.storeBytes(of: effFlags, toByteOffset: 4, as: UInt8.self)
      raw.storeBytes(of: codecId, toByteOffset: 5, as: UInt8.self)
      raw.storeBytes(of: UInt16(0), toByteOffset: 6, as: UInt16.self)
      raw.storeBytes(of: UInt32(payload.count).littleEndian, toByteOffset: 8, as: UInt32.self)
      raw.storeBytes(of: durationUs.littleEndian, toByteOffset: 12, as: UInt32.self)
    }

    sendLock.lock()
    defer { sendLock.unlock() }
    guard socketFD >= 0 else { return false }
    return writeAll(fd: socketFD, data: header) && writeAll(fd: socketFD, data: payload)
  }

  private func startControlReader() {
    let fd = currentSocketFD()
    guard fd >= 0 else { return }

    ctrlQueue.async { [weak self] in
      var cmd: UInt8 = 0
      while let self = self, !self.isBroadcastStopped() {
        let n = Darwin.recv(fd, &cmd, 1, 0)
        if n <= 0 {
          if n < 0 && errno == EINTR { continue }
          if !self.isBroadcastStopped() {
            self.failBroadcast("AstraCast 投映已结束。")
          }
          return
        }
        if cmd == 0x4B { // 'K' = Force IDR Keyframe
          self.requestKeyframe()
        } else if cmd == 0x42 { // 'B' + uint32 LE kbps = Adaptive Bitrate Hint
          guard let buf = self.readExact(fd: fd, count: 4) else { return }
          let kbps = Int(UInt32(buf[0]) | (UInt32(buf[1]) << 8) | (UInt32(buf[2]) << 16) | (UInt32(buf[3]) << 24))
          self.pipelineQueue.async { [weak self] in
            guard let self = self, let sess = self.compressionSession else { return }
            self.currentBitrateKbps = max(600, min(self.config?.bitrateKbps ?? 12000, kbps))
            self.applyEncoderBitrate(sess, kbps: self.currentBitrateKbps)
          }
        } else if cmd == 0x4E { // 'N' + uint16 LE len + UTF-8 JSON {"id","title","body"} = Duel Stage Banner
          guard let hdr = self.readExact(fd: fd, count: 2) else { return }
          let jsonLen = Int(UInt16(hdr[0]) | (UInt16(hdr[1]) << 8))
          guard jsonLen > 0 && jsonLen <= 4096 else { continue }
          guard let jsonBytes = self.readExact(fd: fd, count: jsonLen) else { return }
          if let notice = try? JSONDecoder().decode(NoticePayload.self, from: Data(jsonBytes)) {
            self.postDuelStageNotification(id: notice.id ?? "", title: notice.title, body: notice.body)
          }
        }
      }
    }
  }

  private func readExact(fd: Int32, count: Int) -> [UInt8]? {
    var buf = [UInt8](repeating: 0, count: count)
    var got = 0
    while got < count {
      let r = Darwin.recv(fd, &buf[got], count - got, 0)
      if r <= 0 {
        if r < 0 && errno == EINTR { continue }
        return nil
      }
      got += r
    }
    return buf
  }

  private func postDuelStageNotification(id: String, title: String, body: String) {
    let now = ProcessInfo.processInfo.systemUptime
    let dedupeKey = id.isEmpty ? "\(title)|\(body)" : id
    stateLock.lock()
    if let last = recentNoticeKeys[dedupeKey], (now - last) < 3.5 {
      stateLock.unlock()
      return
    }
    recentNoticeKeys[dedupeKey] = now
    if recentNoticeKeys.count > 64 {
      recentNoticeKeys = recentNoticeKeys.filter { (now - $0.value) < 10.0 }
    }
    stateLock.unlock()

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    if #available(iOS 15.0, *) {
      content.interruptionLevel = .active
    }
    let identifier = id.isEmpty ? "astracast.duel.\(UUID().uuidString)" : "astracast.duel.\(id)"
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.15, repeats: false)
    let req = UNNotificationRequest(
      identifier: identifier,
      content: content,
      trigger: trigger
    )
    UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
  }

  private func openTcpSocket(host: String, port: Int, timeoutMs: Int32) -> (fd: Int32, err: Int32) {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    hints.ai_protocol = IPPROTO_TCP

    var res: UnsafeMutablePointer<addrinfo>?
    let portStr = String(port)
    let gai = getaddrinfo(host, portStr, &hints, &res)
    guard gai == 0, let firstAddr = res else {
      return (-1, gai)
    }
    defer { freeaddrinfo(firstAddr) }

    var lastErr: Int32 = -1
    var ptr: UnsafeMutablePointer<addrinfo>? = firstAddr
    while let ai = ptr {
      let fd = Darwin.socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
      if fd >= 0 {
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let origFlags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)

        let rc = Darwin.connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
        var connected = (rc == 0)
        if !connected {
          let connectErr = errno
          if connectErr == EINPROGRESS {
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let pr = poll(&pfd, 1, timeoutMs)
            if pr > 0 {
              var soErr: Int32 = 0
              var soLen = socklen_t(MemoryLayout<Int32>.size)
              if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0 {
                connected = true
              } else {
                lastErr = soErr
              }
            } else if pr == 0 {
              lastErr = ETIMEDOUT
            } else {
              lastErr = errno
            }
          } else {
            lastErr = connectErr
          }
        }
        if connected {
          _ = fcntl(fd, F_SETFL, origFlags)
          if host == localConfigHost {
            var rcvTimeout = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcvTimeout, socklen_t(MemoryLayout<timeval>.size))
          }
          return (fd, 0)
        }
        Darwin.close(fd)
      } else {
        lastErr = errno
      }
      ptr = ai.pointee.ai_next
    }
    return (-1, lastErr)
  }

  private func writeAll(fd: Int32, data: Data) -> Bool {
    return data.withUnsafeBytes { rawBuf -> Bool in
      guard let base = rawBuf.baseAddress else { return false }
      var sent = 0
      let total = data.count
      while sent < total {
        let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
        if n > 0 {
          sent += n
        } else if n < 0 && errno == EINTR {
          continue
        } else {
          return false
        }
      }
      return true
    }
  }

  private func currentSocketFD() -> Int32 {
    sendLock.lock()
    let fd = socketFD
    sendLock.unlock()
    return fd
  }

  private func closeSocket() {
    sendLock.lock()
    let fd = socketFD
    socketFD = -1
    sendLock.unlock()
    if fd >= 0 {
      Darwin.shutdown(fd, SHUT_RDWR)
      Darwin.close(fd)
    }
  }

  // MARK: - Helpers & Stop Lifecycle

  private func isBroadcastStopped() -> Bool {
    stateLock.lock()
    let s = _stopped
    stateLock.unlock()
    return s
  }

  private func markStopped() {
    stateLock.lock()
    _stopped = true
    stateLock.unlock()
  }

  private func requestKeyframe() {
    stateLock.lock()
    forceNextKeyframe = true
    stateLock.unlock()
  }

  private func decrementInFlight() {
    stateLock.lock()
    if inFlightFrames > 0 {
      inFlightFrames -= 1
    }
    stateLock.unlock()
  }

  private func failBroadcast(_ message: String) {
    stateLock.lock()
    if _stopped {
      stateLock.unlock()
      return
    }
    _stopped = true
    stateLock.unlock()

    closeSocket()
    let err = NSError(
      domain: "com.astracast.broadcast",
      code: 0,
      userInfo: [NSLocalizedDescriptionKey: message]
    )
    finishBroadcastWithError(err)
  }

  private func registerStopObserver() {
    let center = CFNotificationCenterGetDarwinNotifyCenter()
    let observer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
    CFNotificationCenterAddObserver(
      center,
      observer,
      { _, obs, _, _, _ in
        guard let obs = obs else { return }
        let handler = Unmanaged<SampleHandler>.fromOpaque(obs).takeUnretainedValue()
        handler.failBroadcast("已从 AstraCast 停止屏幕投映")
      },
      stopNotificationName as CFString,
      nil,
      .deliverImmediately
    )
  }

  private func unregisterStopObserver() {
    let center = CFNotificationCenterGetDarwinNotifyCenter()
    let observer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
    CFNotificationCenterRemoveEveryObserver(center, observer)
  }
}
