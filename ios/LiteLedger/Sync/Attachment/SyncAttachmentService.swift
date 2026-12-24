import CryptoKit
import Foundation
import UIKit

/// 可选票据照片按需同步服务（Phase 5：默认关闭、仅 Wi-Fi 上传、详情页按需拉取缓存、内容寻址去重）
actor SyncAttachmentService {
    private let repository: SyncRepository
    /// 内存中缓存已知上传成功的 sha256，避免同一会话重复列举或上传
    private var uploadedHashes: Set<String> = []

    init(repository: SyncRepository) {
        self.repository = repository
    }

    static func remotePath(for sha256: String) -> String {
        let clean = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefix = String(clean.prefix(2))
        return "attachments/\(prefix)/\(clean).llbin"
    }

    /// 扫描本地带票据照片的账单，按需上传缺失的压缩版照片（仅限开启开关且处于 Wi-Fi 时调用）
    func uploadPendingAttachmentsIfNeeded(
        using provider: any CloudStorageProvider,
        maxPerRun: Int = 10
    ) async -> Int {
        let enabled = await MainActor.run { repository.syncReceiptPhotosEnabled }
        guard enabled else { return 0 }

        let candidates = await repository.fetchLocalReceiptCandidates(limit: maxPerRun * 2)
        guard !candidates.isEmpty else { return 0 }

        var uploadedCount = 0
        for item in candidates {
            if uploadedCount >= maxPerRun { break }
            guard let jpegData = ReceiptPhotoStore.exportCompressedDataForSync(for: item.localPath),
                  !jpegData.isEmpty else { continue }

            let sha = SHA256.hash(data: jpegData).map { String(format: "%02x", $0) }.joined()
            if item.existingSha256 != sha {
                try? await repository.updateTransactionReceiptMetadata(uid: item.transactionUid, localPath: nil, sha256: sha)
            }
            if uploadedHashes.contains(sha) { continue }

            let dir = "attachments/\(sha.prefix(2))"
            let filePath = Self.remotePath(for: sha)
            // 先查子目录中是否已有该内容哈希，避免重复上传浪费坚果云流量
            if let existing = try? await provider.listDirectory(dir),
               existing.contains(where: { $0.name == "\(sha).llbin" }) {
                uploadedHashes.insert(sha)
                continue
            }

            do {
                try await provider.ensureDirectory(dir)
                // JPEG 自身已压缩，使用 compress: false 跳过多余 Gzip，仍由 LLSY SHA-256 保障完整校验
                let envelope = try SyncEnvelopeCodec.encode(jpegData, compress: false)
                try await provider.upload(filePath, data: envelope)
                uploadedHashes.insert(sha)
                uploadedCount += 1
            } catch {
                // 单张附件上传失败不影响核心账本同步
                continue
            }
        }
        return uploadedCount
    }

    /// 账单详情页按需下载远端票据照片并缓存至本地 `ReceiptPhotoStore`
    func downloadReceiptOnDemand(
        transactionUid: String,
        sha256: String,
        using provider: any CloudStorageProvider
    ) async throws -> UIImage {
        let cleanSha = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanSha.count == 64 else {
            throw SyncEnvelopeError.checksumMismatch
        }
        let rawEnvelope = try await provider.download(Self.remotePath(for: cleanSha))
        let jpegData = try SyncEnvelopeCodec.decode(rawEnvelope)
        let actualSha = SHA256.hash(data: jpegData).map { String(format: "%02x", $0) }.joined()
        guard actualSha == cleanSha else {
            throw SyncEnvelopeError.checksumMismatch
        }
        guard let image = UIImage(data: jpegData) else {
            throw SyncEnvelopeError.decompressionFailed
        }
        if let savedName = ReceiptPhotoStore.saveImageData(jpegData) {
            try? await repository.updateTransactionReceiptMetadata(
                uid: transactionUid,
                localPath: savedName,
                sha256: cleanSha
            )
        }
        uploadedHashes.insert(cleanSha)
        return image
    }
}
