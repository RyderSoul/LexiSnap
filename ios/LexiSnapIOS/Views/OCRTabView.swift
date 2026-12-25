import PhotosUI
import SwiftUI
import UIKit

struct OCRTabView: View {
    @ObservedObject var viewModel: IOSLookupViewModel

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var previewImage: UIImage?
    @State private var recognizedText: String = ""
    @State private var isRecognizing: Bool = false
    @State private var ocrError: String?
    @State private var showCameraSheet: Bool = false
    @State private var showCameraUnavailableAlert: Bool = false
    @State private var ocrTask: Task<Void, Never>?
    @State private var ocrGeneration: UInt64 = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    inputActionCard

                    if let image = previewImage {
                        imagePreviewCard(image)
                    }

                    if isRecognizing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在使用 Apple Vision 离线识别中英文...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    if let ocrError {
                        Label(ocrError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.09))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if !recognizedText.isEmpty {
                        resultCard
                    }

                    shortcutGuideCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("离线 OCR")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                startPhotoOCR(item: newItem)
            }
            .onDisappear {
                cancelPendingOCR()
            }
            .sheet(isPresented: $showCameraSheet) {
                CameraPickerSheet { image in
                    startImageOCR(image: image)
                }
                .ignoresSafeArea()
            }
            .alert("无法打开相机", isPresented: $showCameraUnavailableAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text("当前设备不支持相机或尚未授予相机权限，请前往系统设置开启或使用相册选图。")
            }
        }
    }

    private var inputActionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.green)
                Text("纯本机 Vision 识别 · 图片绝不上传云端")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                    VStack(spacing: 6) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.title3)
                        Text("相册选图")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.accentColor.opacity(0.11))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        showCameraSheet = true
                    } else {
                        showCameraUnavailableAlert = true
                    }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "camera.viewfinder")
                            .font(.title3)
                        Text("相机拍照")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.accentColor.opacity(0.11))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button {
                if let img = UIPasteboard.general.image {
                    startImageOCR(image: img)
                } else {
                    viewModel.showToast("剪贴板中没有图片", isError: true)
                }
            } label: {
                Label("识别剪贴板中的截图", systemImage: "doc.on.clipboard")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func imagePreviewCard(_ image: UIImage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已选图片")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("重新识别") {
                    startImageOCR(image: image)
                }
                .font(.caption.weight(.semibold))
                .disabled(isRecognizing)

                Button("清除", role: .destructive) {
                    cancelPendingOCR()
                    previewImage = nil
                    recognizedText = ""
                    ocrError = nil
                    selectedPhotoItem = nil
                }
                .font(.caption.weight(.semibold))
            }

            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 220)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("识别结果（可编辑删改）", systemImage: "text.alignleft")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    UIPasteboard.general.string = recognizedText
                    viewModel.showToast("已复制识别文本", isError: false)
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            TextEditor(text: $recognizedText)
                .font(.body)
                .frame(minHeight: 120, maxHeight: 240)
                .padding(8)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 10) {
                Button {
                    viewModel.receiveOCRText(recognizedText, forceAI: false)
                } label: {
                    Label("送去查词页", systemImage: "arrow.right.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    viewModel.receiveOCRText(recognizedText, forceAI: true)
                } label: {
                    Label("AI 立即翻译", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            }

            Text(viewModel.settings.autoStreamAIForOCR
                 ? "当前设置：送去查词页时自动触发 AI 翻译（可在「设置」关闭）。"
                 : "当前隐私默认：送去查词页仅执行本机离线查词，不自动发送给 AI。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private var shortcutGuideCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("配合「快捷指令」一键截屏翻译", systemImage: "bolt.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text("在系统「快捷指令」App 新建自动化：1) 截屏 → 2) 调用「用 LexiSnap 离线 OCR 识别图片」，然后绑定到 iPhone「操作按钮」或「轻点背面」，即可随时在任意 App 一键离线识图查词。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func cancelPendingOCR() {
        ocrGeneration &+= 1
        ocrTask?.cancel()
        ocrTask = nil
        isRecognizing = false
    }

    private func startPhotoOCR(item: PhotosPickerItem) {
        cancelPendingOCR()
        let gen = ocrGeneration
        recognizedText = ""
        ocrError = nil
        isRecognizing = true

        ocrTask = Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else {
                    guard ocrGeneration == gen, !Task.isCancelled else { return }
                    ocrError = "无法加载所选图片"
                    isRecognizing = false
                    return
                }
                guard ocrGeneration == gen, !Task.isCancelled else { return }
                previewImage = image

                let text = try await viewModel.ocrService.recognizeText(from: data)
                guard ocrGeneration == gen, !Task.isCancelled else { return }
                recognizedText = text
                isRecognizing = false
            } catch {
                guard ocrGeneration == gen, !Task.isCancelled else { return }
                ocrError = error.localizedDescription
                isRecognizing = false
            }
        }
    }

    private func startImageOCR(image: UIImage) {
        cancelPendingOCR()
        let gen = ocrGeneration
        previewImage = image
        recognizedText = ""
        ocrError = nil
        isRecognizing = true

        ocrTask = Task {
            do {
                let text = try await viewModel.ocrService.recognizeText(from: image)
                guard ocrGeneration == gen, !Task.isCancelled else { return }
                recognizedText = text
                isRecognizing = false
            } catch {
                guard ocrGeneration == gen, !Task.isCancelled else { return }
                ocrError = error.localizedDescription
                isRecognizing = false
            }
        }
    }
}

private struct CameraPickerSheet: UIViewControllerRepresentable {
    let onPicked: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraPickerSheet

        init(parent: CameraPickerSheet) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onPicked(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
