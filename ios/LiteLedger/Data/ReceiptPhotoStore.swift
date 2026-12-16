import Foundation
import UIKit

/// 票据附件照片本地存储（保存为压缩 JPEG 至 Documents/Receipts，返回相对文件名）
enum ReceiptPhotoStore {
    private static var receiptsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("Receipts", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func saveImage(_ image: UIImage) -> String? {
        let resized = resizeIfNeeded(image, maxDimension: 1800)
        guard let jpegData = resized.jpegData(compressionQuality: 0.82) else { return nil }
        let fileName = "receipt_\(UUID().uuidString).jpg"
        let fileUrl = receiptsDirectory.appendingPathComponent(fileName)
        do {
            try jpegData.write(to: fileUrl, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    static func saveImageData(_ data: Data) -> String? {
        guard let image = UIImage(data: data) else { return nil }
        return saveImage(image)
    }

    static func loadImage(for storedPath: String?) -> UIImage? {
        guard let url = resolveUrl(for: storedPath) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    static func deleteImage(for storedPath: String?) {
        guard let url = resolveUrl(for: storedPath) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func resolveUrl(for storedPath: String?) -> URL? {
        guard let raw = storedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("/") {
            let direct = URL(fileURLWithPath: raw)
            if FileManager.default.fileExists(atPath: direct.path) {
                return direct
            }
            let byName = receiptsDirectory.appendingPathComponent(direct.lastPathComponent)
            if FileManager.default.fileExists(atPath: byName.path) {
                return byName
            }
            return nil
        }
        let candidate = receiptsDirectory.appendingPathComponent(raw)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    private static func resizeIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let maxSide = max(size.width, size.height)
        guard maxSide > maxDimension, maxSide > 0 else { return image }
        let scale = maxDimension / maxSide
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
