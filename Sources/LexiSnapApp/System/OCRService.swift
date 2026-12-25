import CoreGraphics
import Foundation
import ImageIO
import Vision

public enum OCRServiceError: Error, LocalizedError, Sendable {
    case alreadyInProgress
    case screenRecordingDenied
    case cancelled
    case captureFailed(String)
    case imageLoadFailed
    case noTextRecognized(screenRecordingGranted: Bool)

    public var errorDescription: String? {
        switch self {
        case .alreadyInProgress:
            return "截图 OCR 正在进行中，请先完成当前选区"
        case .screenRecordingDenied:
            return "未授予「屏幕录制」权限，无法截图 OCR。请前往「偏好设置 → 快捷键与权限」开启（macOS 15+ 授权后可能需要重启 LexiSnap 生效）。"
        case .cancelled:
            return "已取消截图"
        case .captureFailed(let msg):
            return "截图失败（请确认已授予「屏幕录制」权限，macOS 15+ 授权后可能需要重启）：\(msg)"
        case .imageLoadFailed:
            return "无法读取截图图像（请确认已授予「屏幕录制」权限）"
        case .noTextRecognized(let granted):
            if granted {
                return "未在选区中识别到文字"
            } else {
                return "未识别到文字，可能是未授予「屏幕录制」权限。请前往「偏好设置 → 快捷键与权限」开启（macOS 15+ 授权后可能需要重启 LexiSnap）。"
            }
        }
    }
}

/// Interactive region screenshot + offline macOS Vision OCR (English + Simplified Chinese).
/// Uses actor isolation to prevent overlapping interactive capture sessions.
public actor OCRService {
    private var isCapturing: Bool = false

    public init() {}

    public func captureAndRecognize() async throws -> String {
        guard !isCapturing else {
            throw OCRServiceError.alreadyInProgress
        }

        let screenRecordingGranted = PermissionChecker.isScreenRecordingGranted()
        guard screenRecordingGranted else {
            _ = PermissionChecker.requestScreenRecording()
            throw OCRServiceError.screenRecordingDenied
        }

        isCapturing = true
        defer { isCapturing = false }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexisnap_ocr_\(UUID().uuidString).png")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        try await runInteractiveScreenCapture(outputURL: tempURL)

        guard FileManager.default.fileExists(atPath: tempURL.path) else {
            throw OCRServiceError.cancelled
        }

        guard let source = CGImageSourceCreateWithURL(tempURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw OCRServiceError.imageLoadFailed
        }

        let recognized = try await recognizeText(in: cgImage)
        let cleaned = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw OCRServiceError.noTextRecognized(screenRecordingGranted: PermissionChecker.isScreenRecordingGranted())
        }
        return cleaned
    }

    private func runInteractiveScreenCapture(outputURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            // -i: interactive, -s: selection only, -x: silent (no shutter sound)
            process.arguments = ["-i", "-s", "-x", outputURL.path]

            process.terminationHandler = { proc in
                if proc.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    // User pressing Esc exits with non-zero and leaves no output file
                    if !FileManager.default.fileExists(atPath: outputURL.path) {
                        continuation.resume(throwing: OCRServiceError.cancelled)
                    } else {
                        continuation.resume(throwing: OCRServiceError.captureFailed("退出码 \(proc.terminationStatus)"))
                    }
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: OCRServiceError.captureFailed(error.localizedDescription))
            }
        }
    }

    private func recognizeText(in cgImage: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US", "zh-Hans"]
                request.usesLanguageCorrection = true
                request.automaticallyDetectsLanguage = true

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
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
    }
}
