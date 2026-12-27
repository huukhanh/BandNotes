import SwiftUI
import UIKit

public struct NoteEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: NoteItem
    @State private var activeTab: Int = 0 // 0 = Edit, 1 = Band Preview

    public let existingTags: [String]
    public let onSave: (NoteItem) -> Void
    public let onDelete: (() -> Void)?

    public init(
        note: NoteItem,
        existingTags: [String],
        onSave: @escaping (NoteItem) -> Void,
        onDelete: (() -> Void)? = nil
    ) {
        _draft = State(initialValue: note)
        self.existingTags = existingTags
        self.onSave = onSave
        self.onDelete = onDelete
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Chế độ", selection: $activeTab) {
                    Text("Soạn thảo").tag(0)
                    Text("Xem trước Band 212×520").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                if activeTab == 0 {
                    editorBody
                } else {
                    ScrollView {
                        BandPreviewView(note: draft)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(draft.title.isEmpty ? "Ghi chú mới" : draft.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        onSave(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private var editorBody: some View {
        Form {
            Section("Thông tin") {
                TextField("Tiêu đề văn bản", text: $draft.title)

                HStack {
                    Image(systemName: "tag")
                        .foregroundColor(.accentColor)
                    TextField("Thư mục / Thẻ (VD: Công việc, Học tập)", text: $draft.tag)
                }

                if !existingTags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(existingTags, id: \.self) { tag in
                                Button {
                                    draft.tag = tag
                                } label: {
                                    Text("#\(tag)")
                                        .font(.caption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(draft.tag == tag ? Color.accentColor : Color.secondary.opacity(0.15))
                                        .foregroundColor(draft.tag == tag ? .white : .primary)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("Tùy chọn đẩy lên Mi Band") {
                Toggle(isOn: $draft.isPinned) {
                    Label("Ghim lên đầu (★)", systemImage: "star.fill")
                }
                Toggle(isOn: $draft.syncToBand) {
                    Label("Đồng bộ lên Band", systemImage: "applewatch.radiowaves.left.and.right")
                }
                Picker("Định dạng trên Band", selection: Binding(
                    get: { draft.effectiveRenderMode },
                    set: { draft.effectiveRenderMode = $0 }
                )) {
                    ForEach(BandRenderMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                if draft.effectiveRenderMode == .markdown {
                    Toggle(isOn: Binding(
                        get: { draft.effectiveRenderLatexImages },
                        set: { draft.effectiveRenderLatexImages = $0 }
                    )) {
                        Label("Công thức LaTeX chuẩn (PNG)", systemImage: "function")
                    }
                }
                Text(draft.effectiveRenderMode == .markdown && draft.effectiveRenderLatexImages
                     ? "Công thức ngắn ($x^2$, $F_1$) hiển thị dạng chữ gọn; công thức khối ($$...$$) và phân số/căn/tích phân phức tạp tự render thành ảnh LaTeX sắc nét có vuốt ngang."
                     : draft.effectiveRenderMode.descriptionText)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section {
                TextEditor(text: $draft.rawContent)
                    .font(.body)
                    .frame(minHeight: 240)
            } header: {
                HStack {
                    Text("Nội dung (Markdown hoặc văn bản thuần)")
                    Spacer()
                    Button {
                        if let clip = UIPasteboard.general.string, !clip.isEmpty {
                            if draft.rawContent.isEmpty {
                                draft.rawContent = clip
                            } else {
                                draft.rawContent += "\n" + clip
                            }
                        }
                    } label: {
                        Label("Dán", systemImage: "doc.on.clipboard")
                            .font(.caption)
                    }
                }
            }

            if let onDelete {
                Section {
                    Button(role: .destructive) {
                        onDelete()
                        dismiss()
                    } label: {
                        Label("Xóa ghi chú này", systemImage: "trash")
                    }
                }
            }
        }
    }
}
