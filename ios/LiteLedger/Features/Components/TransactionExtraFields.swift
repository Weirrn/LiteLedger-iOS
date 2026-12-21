import PhotosUI
import SwiftUI
import UIKit

/// 自适应换行流式布局（用于标签胶囊展示与多选）
struct TagFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// 表单内多选标签区（带快捷管理入口，在新增与编辑账单中复用）
struct TagSelectionSectionContent: View {
    let preferences: PreferencesStore
    @Binding var selectedTags: [String]
    let onOpenManageTags: () -> Void
    @State private var showAll = false

    private var allDisplayTagNames: [String] {
        var names = preferences.billTags.map(\.name)
        for t in selectedTags where !names.contains(t) {
            names.append(t)
        }
        return names
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if allDisplayTagNames.isEmpty {
                HStack {
                    Text("暂无标签，可点击右侧新建管理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("新建标签", action: onOpenManageTags)
                        .font(.caption.weight(.semibold))
                }
            } else {
                let names = allDisplayTagNames
                let visible = showAll ? names : names.enumerated().compactMap { index, name in
                    index < 6 || selectedTags.contains(name) ? name : nil
                }
                TagFlowLayout(spacing: 8) {
                    ForEach(visible, id: \.self) { tagName in
                        let isSelected = selectedTags.contains(tagName)
                        let color = preferences.tagColor(for: tagName)
                        Button {
                            toggleTag(tagName)
                        } label: {
                            HStack(spacing: 4) {
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.weight(.bold))
                                } else {
                                    Circle()
                                        .fill(color)
                                        .frame(width: 6, height: 6)
                                }
                                Text(tagName)
                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.14) : Color(.quaternarySystemFill),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                    if showAll || visible.count < names.count {
                        Button(showAll ? "收起" : "更多") { showAll.toggle() }
                            .font(.footnote)
                            .frame(minWidth: 44, minHeight: 44)
                            .buttonStyle(.borderless)
                    }
                    Button("管理标签", action: onOpenManageTags)
                        .font(.footnote)
                        .frame(minHeight: 44)
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func toggleTag(_ name: String) {
        if let idx = selectedTags.firstIndex(of: name) {
            selectedTags.remove(at: idx)
        } else {
            selectedTags.append(name)
        }
    }
}

/// 票据照片附件选择/预览行（支持从相册选取、拍照、点击大图预览、删除）
struct ReceiptAttachmentSectionContent: View {
    @Binding var receiptImage: UIImage?
    let onRemove: () -> Void

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showFullPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let image = receiptImage {
                HStack(spacing: 12) {
                    Button {
                        showFullPreview = true
                    } label: {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("已附加票据照片")
                            .font(.subheadline.weight(.medium))
                        HStack(spacing: 10) {
                            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                Text("更换")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(role: .destructive) {
                                onRemove()
                            } label: {
                                Text("移除")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 10) {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        HStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle")
                            Text("相册选图")
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)

                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button {
                            showCamera = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "camera")
                                Text("拍照")
                            }
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let uiImage = UIImage(data: data) {
                    await MainActor.run {
                        receiptImage = uiImage
                        selectedPhotoItem = nil
                    }
                }
            }
        }
        .sheet(isPresented: $showCamera) {
            ReceiptCameraPicker { img in
                receiptImage = img
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showFullPreview) {
            if let img = receiptImage {
                FullScreenReceiptViewer(image: img)
            }
        }
    }
}

/// 全屏查看票据附件照片
struct FullScreenReceiptViewer: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("票据附件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct ReceiptCameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onPicked: (UIImage) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(dismiss: dismiss, onPicked: onPicked)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let dismiss: DismissAction
        let onPicked: (UIImage) -> Void

        init(dismiss: DismissAction, onPicked: @escaping (UIImage) -> Void) {
            self.dismiss = dismiss
            self.onPicked = onPicked
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage {
                onPicked(img)
            }
            dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }
    }
}

struct FundingSourceField: View {
    @Binding var selection: String
    let sources: [String]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wallet.bifold")
                .foregroundStyle(.secondary)
                .frame(width: 22)
            TextField("资金来源", text: $selection)
                .accessibilityLabel("资金来源")
            Menu {
                Button("不填") { selection = "" }
                ForEach(sources, id: \.self) { source in
                    Button { selection = source } label: {
                        if selection == source {
                            Label(source, systemImage: "checkmark")
                        } else {
                            Text(source)
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.subheadline.weight(.medium))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("选择资金来源")
        }
    }
}
