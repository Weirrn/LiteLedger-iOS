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

/// 可复用的彩色分类图标网格（用于记一笔与编辑账单，统一交互与视觉语言）
struct CategoryIconGridPicker: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    let categories: [LedgerCategory]
    @Binding var selection: String
    @Binding var showAll: Bool
    var onSelect: (() -> Void)? = nil
    var onToggleExpand: (() -> Void)? = nil

    private var columnsCount: Int {
        if typeSize.isAccessibilitySize { return 2 }
        return typeSize >= .xLarge ? 4 : 5
    }

    private var visibleCategories: [LedgerCategory] {
        let capacity = columnsCount * 2
        guard !showAll, categories.count > capacity else { return categories }
        var visible = Array(categories.prefix(capacity - 1))
        if !visible.contains(where: { $0.id == selection }),
           let selected = categories.first(where: { $0.id == selection }) {
            visible[visible.count - 1] = selected
        }
        return visible
    }

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columnsCount),
            spacing: 8
        ) {
            ForEach(visibleCategories) { cat in
                let isSelected = selection == cat.id
                Button {
                    selection = cat.id
                    onSelect?()
                } label: {
                    VStack(spacing: 5) {
                        CategoryIconBadge(category: cat, size: 36)
                            .overlay {
                                if isSelected {
                                    Circle()
                                        .strokeBorder(cat.color, lineWidth: 1.8)
                                        .frame(width: 38, height: 38)
                                }
                            }
                            .overlay(alignment: .bottomTrailing) {
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(Color(.systemBackground), cat.color)
                                        .font(.system(size: 14, weight: .bold))
                                        .offset(x: 2, y: 2)
                                        .accessibilityHidden(true)
                                }
                            }
                        Text(cat.name)
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isSelected ? cat.color.opacity(0.09) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

            if categories.count > columnsCount * 2 {
                Button {
                    onToggleExpand?()
                    showAll.toggle()
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: showAll ? "chevron.up" : "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .background(Color(.quaternarySystemFill), in: Circle())
                        Text(showAll ? "收起" : "更多")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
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
        VStack(alignment: .leading, spacing: 8) {
            if allDisplayTagNames.isEmpty {
                HStack {
                    Text("暂无标签，可点击右侧新建管理")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("新建标签", action: onOpenManageTags)
                        .font(.footnote.weight(.semibold))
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
                            HStack(spacing: 5) {
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                } else {
                                    Circle()
                                        .fill(color)
                                        .frame(width: 6, height: 6)
                                }
                                Text(tagName)
                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? color.opacity(0.15) : Color(.quaternarySystemFill),
                                in: Capsule()
                            )
                            .overlay {
                                if isSelected {
                                    Capsule()
                                        .strokeBorder(color.opacity(0.35), lineWidth: 0.75)
                                }
                            }
                            .foregroundStyle(isSelected ? color : Color.secondary)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                    if showAll || visible.count < names.count {
                        Button(showAll ? "收起" : "更多") { showAll.toggle() }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .buttonStyle(.plain)
                    }
                    Button(action: onOpenManageTags) {
                        HStack(spacing: 3) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 10, weight: .semibold))
                            Text("管理")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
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

/// 全屏查看票据附件 / 交易凭证照片（支持双指缩放、双击放大与拖拽浏览）
struct FullScreenReceiptViewer: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    var title: String = "交易凭证"

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private let minScale: CGFloat = 1.0
    private let maxScale: CGFloat = 4.5

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let size = proxy.size
                ZStack {
                    Color.black.ignoresSafeArea()
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(scale)
                        .offset(offset)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    let proposed = lastScale * value.magnification
                                    scale = min(max(proposed, minScale), maxScale)
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                    if scale <= 1.01 {
                                        withAnimation(.snappy(duration: 0.22)) {
                                            scale = 1.0
                                            lastScale = 1.0
                                            offset = .zero
                                            lastOffset = .zero
                                        }
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { value in
                                    guard scale > 1.01 else { return }
                                    let maxX = (size.width * (scale - 1)) / 2
                                    let maxY = (size.height * (scale - 1)) / 2
                                    let nextW = lastOffset.width + value.translation.width
                                    let nextH = lastOffset.height + value.translation.height
                                    offset = CGSize(
                                        width: min(max(nextW, -maxX), maxX),
                                        height: min(max(nextH, -maxY), maxY)
                                    )
                                }
                                .onEnded { _ in
                                    lastOffset = offset
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.snappy(duration: 0.24)) {
                                if scale > 1.05 {
                                    scale = 1.0
                                    lastScale = 1.0
                                    offset = .zero
                                    lastOffset = .zero
                                } else {
                                    scale = 2.4
                                    lastScale = 2.4
                                }
                            }
                        }
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black.opacity(0.75), for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if scale > 1.05 {
                        Button("重置") {
                            withAnimation(.snappy(duration: 0.2)) {
                                scale = 1.0
                                lastScale = 1.0
                                offset = .zero
                                lastOffset = .zero
                            }
                        }
                    }
                }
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
    var placeholder: String = "资金来源"

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wallet.bifold")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            TextField(placeholder, text: $selection)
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
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("选择资金来源")
        }
    }
}
