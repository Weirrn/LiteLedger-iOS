import CryptoKit
import Foundation
import ImageIO
import UIKit
import Vision

/// Apple Vision 本地离线中文 OCR 引擎（支持长图切片、坐标还原与 SHA256 图像指纹）
enum VisionOcrEngine {

    static func computeImageHash(data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.compactMap { String(format: "%02x", $0) }.joined()
    }

    /// 将图片等比缩放并压缩为 JPEG Base64 Data URL（仅在用户授权上传原图时调用）
    static func encodeImageDataUrl(image: UIImage, maxDimension: CGFloat = 1440, quality: CGFloat = 0.78) -> String? {
        let size = image.size
        let maxSide = max(size.width, size.height)
        let targetImage: UIImage
        if maxSide > maxDimension && maxSide > 0 {
            let scale = maxDimension / maxSide
            let newSize = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: newSize)
            targetImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            targetImage = image
        }
        guard let jpeg = targetImage.jpegData(compressionQuality: quality) else { return nil }
        return "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
    }

    /// 低内存安全解码图片（通过 ImageIO 边解码边降采样并自动处理 EXIF 方向，降低后台批处理内存峰值）
    static func decodeDownsampledCGImage(from data: Data, maxPixelSize: Int = 2400) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            return nil
        }

        var targetMaxPixel = maxPixelSize
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let rawW = props[kCGImagePropertyPixelWidth] as? Int,
           let rawH = props[kCGImagePropertyPixelHeight] as? Int,
           rawW > 0, rawH > 0 {
            let shortSide = min(rawW, rawH)
            let longSide = max(rawW, rawH)
            // 长截图保留足够宽度供切片 OCR，避免被过度压缩丢失细小中文
            if Double(longSide) > Double(shortSide) * 2.4 && shortSide > 0 {
                let desiredScale = min(1.0, 1280.0 / Double(shortSide))
                targetMaxPixel = min(6400, max(maxPixelSize, Int(Double(longSide) * desiredScale)))
            } else {
                targetMaxPixel = min(longSide, maxPixelSize)
            }
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(640, targetMaxPixel)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// 直接对原始图片二进制数据执行低内存异步 OCR（无需在主线程构造 UIImage）
    static func recognize(imageData: Data, maxPixelSize: Int = 2400) async throws -> OcrDocument {
        let cgImage: CGImage? = await Task.detached(priority: .utility) {
            if let downsampled = decodeDownsampledCGImage(from: imageData, maxPixelSize: maxPixelSize) {
                return downsampled
            }
            guard let uiImage = UIImage(data: imageData) else { return nil }
            return normalizeOrientation(uiImage)?.cgImage
        }.value

        guard let cgImage else {
            return OcrDocument(fullText: "", lines: [], imageWidth: 0, imageHeight: 0, segmentCount: 1)
        }
        return try await recognize(cgImage: cgImage)
    }

    static func recognize(image: UIImage) async throws -> OcrDocument {
        guard let cgImage = normalizeOrientation(image)?.cgImage else {
            return OcrDocument(fullText: "", lines: [], imageWidth: 0, imageHeight: 0, segmentCount: 1)
        }
        return try await recognize(cgImage: cgImage)
    }

    private static func recognize(cgImage: CGImage) async throws -> OcrDocument {
        let width = cgImage.width
        let height = cgImage.height

        // 长截图自动分段切片，避免 Vision 压缩导致文字丢失
        if Double(height) > Double(width) * 2.4 && height > 2200 {
            let sliceHeight = min(1800, max(1200, width * 2))
            let overlap = 120
            var yOffset = 0
            var allLines: [OcrTextLine] = []
            var segmentCount = 0

            while yOffset < height {
                try Task.checkCancellation()
                let currentH = min(sliceHeight, height - yOffset)
                let cropRect = CGRect(x: 0, y: yOffset, width: width, height: currentH)
                if let cropped = cgImage.cropping(to: cropRect) {
                    let sliceLines = try await recognizeSingle(cgImage: cropped, yOffset: yOffset)
                    allLines.append(contentsOf: sliceLines)
                    segmentCount += 1
                }
                if yOffset + currentH >= height { break }
                yOffset += (sliceHeight - overlap)
            }

            let deduped = deduplicateOverlappingLines(allLines)
            let fullText = deduped.map(\.text).joined(separator: "\n")
            return OcrDocument(
                fullText: fullText,
                lines: deduped,
                imageWidth: width,
                imageHeight: height,
                segmentCount: max(1, segmentCount)
            )
        } else {
            let lines = try await recognizeSingle(cgImage: cgImage, yOffset: 0)
            let fullText = lines.map(\.text).joined(separator: "\n")
            return OcrDocument(
                fullText: fullText,
                lines: lines,
                imageWidth: width,
                imageHeight: height,
                segmentCount: 1
            )
        }
    }

    private static func recognizeSingle(cgImage: CGImage, yOffset: Int) async throws -> [OcrTextLine] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])

            let observations = request.results ?? []
            let w = Double(cgImage.width)
            let h = Double(cgImage.height)

            var parsed: [OcrTextLine] = []
            parsed.reserveCapacity(observations.count)
            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }

                // Vision boundingBox 原点在左下角，转换为左上角像素坐标
                let box = obs.boundingBox
                let left = Int(box.minX * w)
                let right = Int(box.maxX * w)
                let top = Int((1.0 - box.maxY) * h) + yOffset
                let bottom = Int((1.0 - box.minY) * h) + yOffset

                parsed.append(
                    OcrTextLine(
                        text: text,
                        boundingBox: OcrBoundingBox(left: left, top: top, right: right, bottom: bottom),
                        confidence: candidate.confidence
                    )
                )
            }

            return parsed.sorted { lhs, rhs in
                let ly = lhs.boundingBox?.centerY ?? 0
                let ry = rhs.boundingBox?.centerY ?? 0
                if abs(ly - ry) <= 18 {
                    return (lhs.boundingBox?.left ?? 0) < (rhs.boundingBox?.left ?? 0)
                }
                return ly < ry
            }
        }.value
    }

    private static func deduplicateOverlappingLines(_ lines: [OcrTextLine]) -> [OcrTextLine] {
        let sorted = lines.sorted { ($0.boundingBox?.top ?? 0) < ($1.boundingBox?.top ?? 0) }
        var result: [OcrTextLine] = []
        for line in sorted {
            let isDup = result.suffix(6).contains { prev in
                prev.text == line.text && abs((prev.boundingBox?.centerY ?? 0) - (line.boundingBox?.centerY ?? 0)) < 36
            }
            if !isDup {
                result.append(line)
            }
        }
        return result
    }

    private static func normalizeOrientation(_ image: UIImage) -> UIImage? {
        if image.imageOrientation == .up { return image }
        let renderer = UIGraphicsImageRenderer(size: image.size)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}
