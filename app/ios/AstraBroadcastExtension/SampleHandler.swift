import CoreImage
import CoreMedia
import Foundation
import ReplayKit
import VideoToolbox

/// Memory-budgeted (<25 MB) ReplayKit Broadcast Upload Extension for AstraCast iOS.
///
/// Relays compressed video frames from iOS system screen capture over the shared
/// App Group Unix Domain Socket (`rtc_SSFD`) into the main Flutter WebRTC publisher,
/// where hardware VideoToolbox H.264 delivers smooth 1080p60 screen sharing.
final class SampleHandler: RPBroadcastSampleHandler {
  private let appGroupId = "group.com.astracast.shared"
  private let socketFileName = "rtc_SSFD"
  private let stopNotificationName = "com.astracast.broadcast.stop"

  private var socketFD: Int32 = -1
  private let ioQueue = DispatchQueue(label: "com.astracast.broadcast.io", qos: .userInteractive)
  private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
  private var isWriting = false

  override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
    registerStopObserver()
    ioQueue.async { [weak self] in
      self?.connectToHostAppSocket()
    }
  }

  override func broadcastPaused() {}

  override func broadcastResumed() {}

  override func broadcastFinished() {
    unregisterStopObserver()
    ioQueue.sync {
      self.closeSocket()
    }
  }

  override func processSampleBuffer(
    _ sampleBuffer: CMSampleBuffer,
    with sampleBufferType: RPSampleBufferType
  ) {
    guard sampleBufferType == .video else { return }
    guard CMSampleBufferIsValid(sampleBuffer) else { return }

    // Drop frame immediately if previous frame is still transmitting to protect the 50MB iOS extension limit.
    if isWriting { return }

    guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

    let orientationNum = CMGetAttachment(
      sampleBuffer,
      key: RPVideoSampleOrientationKey as CFString,
      attachmentModeOut: nil
    ) as? NSNumber
    let orientation = orientationNum?.uint32Value ?? CGImagePropertyOrientation.up.rawValue

    // Encode inside tight autoreleasepool so CVPixelBuffer & Data are freed immediately.
    isWriting = true
    ioQueue.async { [weak self] in
      defer { self?.isWriting = false }
      guard let self = self else { return }
      autoreleasepool {
        if self.socketFD < 0 {
          self.connectToHostAppSocket()
        }
        guard self.socketFD >= 0 else { return }
        self.sendPixelBufferFrame(imageBuffer, orientation: orientation)
      }
    }
  }

  private func socketPath() -> String? {
    guard let container = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupId
    ) else {
      return nil
    }
    return container.appendingPathComponent(socketFileName).path
  }

  private func connectToHostAppSocket() {
    closeSocket()
    guard let path = socketPath() else { return }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }

    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    path.withCString { cstr in
      withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
        strncpy(ptr, cstr, maxLen - 1)
      }
    }

    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let res = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        Darwin.connect(fd, sa, addrLen)
      }
    }
    if res == 0 {
      socketFD = fd
    } else {
      Darwin.close(fd)
    }
  }

  private func closeSocket() {
    if socketFD >= 0 {
      Darwin.close(socketFD)
      socketFD = -1
    }
  }

  /// Scales Retina capture to max 1080p preserving aspect ratio and emits HTTP-like framed JPEG
  /// compatible with flutter_webrtc's iOS SocketConnection / SampleUploader.
  private func sendPixelBufferFrame(_ pixelBuffer: CVPixelBuffer, orientation: UInt32) {
    let srcW = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
    let srcH = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
    let maxDim: CGFloat = 1920.0
    let scale = min(1.0, maxDim / max(srcW, srcH))

    var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
    if scale < 0.999 {
      ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let jpegData = ciContext.jpegRepresentation(
      of: ciImage,
      colorSpace: colorSpace,
      options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.78]
    ) else {
      return
    }

    let outW = Int(ciImage.extent.width)
    let outH = Int(ciImage.extent.height)
    let header =
      "HTTP/1.1 200 OK\r\n" +
      "Content-Length: \(jpegData.count)\r\n" +
      "Buffer-Width: \(outW)\r\n" +
      "Buffer-Height: \(outH)\r\n" +
      "Buffer-Orientation: \(orientation)\r\n\r\n"

    guard let headerData = header.data(using: .utf8) else { return }
    var packet = Data(capacity: headerData.count + jpegData.count)
    packet.append(headerData)
    packet.append(jpegData)

    let ok = packet.withUnsafeBytes { rawBuf -> Bool in
      guard let base = rawBuf.baseAddress else { return false }
      var total = 0
      while total < packet.count {
        let written = Darwin.send(socketFD, base.advanced(by: total), packet.count - total, 0)
        if written <= 0 {
          return false
        }
        total += written
      }
      return true
    }

    if !ok {
      closeSocket()
    }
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
        let err = NSError(
          domain: "com.astracast.broadcast",
          code: 0,
          userInfo: [NSLocalizedDescriptionKey: "已从 AstraCast 停止屏幕投映"]
        )
        handler.finishBroadcastWithError(err)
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
