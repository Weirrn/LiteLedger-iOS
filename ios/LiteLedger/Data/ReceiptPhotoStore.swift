import CryptoKit
import Foundation
import UIKit

/// 票据附件照片本地存储（保存为压缩 JPEG 至 Documents/Receipts，返回相对文件名）
enum ReceiptPhotoStore {
    /// 自动记账凭证前缀（与普通手动/拍照票据区分，默认仅保存本机，不纳入 WebDAV 自动上传）
    static let autoVoucherPrefix = "auto_voucher_"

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

    /// 保存自动记账关联的交易凭证（独立 `auto_voucher_` 前缀，确保默认仅存本机）
    static func saveAutoVoucherImageData(_ data: Data) -> String? {
        guard let image = UIImage(data: data) else { return nil }
        let resized = resizeIfNeeded(image, maxDimension: 1800)
        guard let jpegData = resized.jpegData(compressionQuality: 0.84) else { return nil }
        let fileName = "\(autoVoucherPrefix)\(UUID().uuidString).jpg"
        let fileUrl = receiptsDirectory.appendingPathComponent(fileName)
        do {
            try jpegData.write(to: fileUrl, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    static func isAutoAccountingVoucher(_ storedPath: String?) -> Bool {
        guard let raw = storedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let name = URL(fileURLWithPath: raw).lastPathComponent
        return name.hasPrefix(autoVoucherPrefix)
    }

    static func fileSize(for storedPath: String?) -> Int64 {
        guard let url = resolveUrl(for: storedPath),
              let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else {
            return 0
        }
        return Int64(max(0, size))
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

    /// 计算票据本地图片的内容 SHA-256（十六进制小写），用于跨设备内容寻址与去重
    static func sha256Hex(for storedPath: String?) -> String? {
        guard let url = resolveUrl(for: storedPath),
              let data = try? Data(contentsOf: url), !data.isEmpty else {
            return nil
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 导出适用于云端按需同步的轻量压缩版本（控制坚果云免费版月流量消耗）
    static func exportCompressedDataForSync(
        for storedPath: String?,
        maxDimension: CGFloat = 1280,
        quality: CGFloat = 0.72
    ) -> Data? {
        guard let image = loadImage(for: storedPath) else { return nil }
        let resized = resizeIfNeeded(image, maxDimension: maxDimension)
        return resized.jpegData(compressionQuality: quality)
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
