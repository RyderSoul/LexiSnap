import SwiftUI

@main
struct LexiSnapIOSApp: App {
    @StateObject private var viewModel = IOSLookupViewModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootTabView(viewModel: viewModel)
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        viewModel.checkClipboardOnForeground()
                    }
                }
        }
    }
}

private struct RootTabView: View {
    @ObservedObject var viewModel: IOSLookupViewModel

    var body: some View {
        TabView(selection: $viewModel.selectedTab) {
            LookupTabView(viewModel: viewModel)
                .tabItem {
                    Label("查词", systemImage: "text.magnifyingglass")
                }
                .tag(AppTab.lookup)

            OCRTabView(viewModel: viewModel)
                .tabItem {
                    Label("离线 OCR", systemImage: "doc.viewfinder")
                }
                .tag(AppTab.ocr)

            SettingsTabView(viewModel: viewModel)
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
        .overlay(alignment: .bottom) {
            if let toast = viewModel.toastMessage {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.toastIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                    Text(toast)
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    (viewModel.toastIsError ? Color.red : Color.accentColor)
                        .opacity(0.95)
                )
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .padding(.bottom, 64)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.18), value: viewModel.toastMessage)
    }
}
