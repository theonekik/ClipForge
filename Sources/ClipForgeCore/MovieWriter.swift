import AVFoundation
import VideoToolbox
import CoreGraphics
import CoreVideo

/// Streams CGImage frames into a movie file. Frames are drawn into pooled
/// pixel buffers and handed to the encoder immediately; nothing accumulates.
public actor MovieWriter {
    public enum Codec: Sendable { case h264, hevc, proRes4444, hevcWithAlpha }

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let format: RenderFormat
    private let hasAlpha: Bool
    public private(set) var framesWritten = 0

    public init(url: URL, format: RenderFormat, codec: Codec) throws {
        try? FileManager.default.removeItem(at: url)
        self.format = format
        hasAlpha = codec == .proRes4444 || codec == .hevcWithAlpha
        let fileType: AVFileType = hasAlpha ? .mov : .mp4
        writer = try AVAssetWriter(outputURL: url, fileType: fileType)

        var settings: [String: Any] = [
            AVVideoWidthKey: format.width,
            AVVideoHeightKey: format.height,
        ]
        switch codec {
        case .h264:
            settings[AVVideoCodecKey] = AVVideoCodecType.h264
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: format.width * format.height * 5]
        case .hevc:
            settings[AVVideoCodecKey] = AVVideoCodecType.hevc
            // Final quality: film pieces are copied into the export as they are.
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: format.width * format.height * 5]
        case .proRes4444:
            settings[AVVideoCodecKey] = AVVideoCodecType.proRes4444
        case .hevcWithAlpha:
            // Graphics layers: mostly transparent, so far smaller than ProRes.
            settings[AVVideoCodecKey] = AVVideoCodecType.hevcWithAlpha
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: format.width * format.height * 4,
                kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.9,
            ]
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: format.width,
            kCVPixelBufferHeightKey as String: format.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
    }

    public func append(_ image: CGImage) async throws { try await append([image]) }

    /// Appends one frame made of `layers` drawn bottom to top.
    public func append(_ layers: [CGImage]) async throws {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw CocoaError(.fileWriteUnknown) }

        CVPixelBufferLockBaseAddress(buffer, [])
        let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: format.width, height: format.height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let rect = CGRect(x: 0, y: 0, width: format.width, height: format.height)
        if hasAlpha { ctx.clear(rect) }
        for image in layers { ctx.draw(image, in: rect) }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let time = CMTime(value: CMTimeValue(framesWritten), timescale: CMTimeScale(format.fps))
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        framesWritten += 1
    }

    public func finish() async throws {
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
