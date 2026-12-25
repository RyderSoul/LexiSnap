import CoreGraphics
import Foundation
import ImageIO
import UIKit
import Vision

public enum IOSOCRServiceError: Error, LocalizedError, Sendable {
    case invalidImage
    case noTextRecognized

    public var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取所选图片数据"
        case .noTextRecognized:
            return "未在图片中识别到文字"
        }
    }
}

/// Offline Apple Vision OCR service for iOS (English + Simplified Chinese).
/// Runs completely on-device without uploading images to any server,
/// and downsamples oversized images (longest edge <= 3000px) to cap memory usage.
public actor IOSOCRService {
    private static let maxPixelDimension: CGFloat = 3000

    public init() {}

    public func recognizeText(from image: UIImage) async throws -> String {
        guard let prepared = prepareCGImage(from: image) else {
            throw IOSOCRServiceError.invalidImage
        }
        return try await recognizeText(in: prepared.cgImage, orientation: prepared.orientation)
    }

    public func recognizeText(from data: Data) async throws -> String {
        if let prepared = prepareCGImage(from: data) {
            return try await recognizeText(in: prepared.cgImage, orientation: prepared.orientation)
        }
        guard let image = UIImage(data: data) else {
            throw IOSOCRServiceError.invalidImage
        }
        return try await recognizeText(from: image)
    }

    public func recognizeText(
        in cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up
    ) async throws -> String {
        let recognized = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US", "zh-Hans"]
                request.usesLanguageCorrection = true
                request.automaticallyDetectsLanguage = true

                let handler = VNImageRequestHandler(
                    cgImage: cgImage,
                    orientation: orientation,
                    options: [:]
                )
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                    continuation.resume(returning: lines.joined(separator: "\n"))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        let cleaned = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw IOSOCRServiceError.noTextRecognized
        }
        return cleaned
    }

    /// Uses ImageIO thumbnail decoding to downsample directly from compressed bytes
    /// without ever materializing a full 48MP bitmap in RAM.
    private func prepareCGImage(from data: Data) -> (cgImage: CGImage, orientation: CGImagePropertyOrientation)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(Self.maxPixelDimension)
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        // `kCGImageSourceCreateThumbnailWithTransform: true` already applies EXIF orientation.
        return (thumb, .up)
    }

    private func prepareCGImage(from image: UIImage) -> (cgImage: CGImage, orientation: CGImagePropertyOrientation)? {
        let baseCG: CGImage?
        if let cg = image.cgImage {
            baseCG = cg
        } else if let ci = image.ciImage {
            baseCG = CIContext().createCGImage(ci, from: ci.extent)
        } else {
            baseCG = nil
        }
        guard let cg = baseCG else { return nil }

        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let longest = max(w, h)
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        guard longest > Self.maxPixelDimension else {
            return (cg, orientation)
        }

        let scale = Self.maxPixelDimension / longest
        let targetW = max(1, Int((w * scale).rounded()))
        let targetH = max(1, Int((h * scale).rounded()))
        let colorSpace = cg.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (cg, orientation)
        }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let resized = ctx.makeImage() else {
            return (cg, orientation)
        }
        return (resized, orientation)
    }
}

private extension CGImagePropertyOrientation {
    init(_ uiOrientation: UIImage.Orientation) {
        switch uiOrientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
