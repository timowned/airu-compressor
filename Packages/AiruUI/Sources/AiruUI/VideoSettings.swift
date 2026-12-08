import SwiftUI
import AiruCore

/// Uses the existing Scale/Resolution row geometry for the video settings.
struct VideoSettings: View {
    @Bindable var model: CompressionViewModel
    @State private var fpsText = ""
    @FocusState private var fpsFocused: Bool
    private var reference: ImageJobViewModel? {
        let videos = model.operationJobs.filter { $0.isVideo }.sorted { $0.importOrder < $1.importOrder }
        return videos.first(where: { $0.status != .completed }) ?? videos.first
    }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                label("FPS")
                TextField("", text: $fpsText)
                    .textFieldStyle(.plain).multilineTextAlignment(.center)
                    .focused($fpsFocused).padding(.horizontal, 10)
                    .frame(width: 60, height: 39)
                    .background(Color(white: 24/255), in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        if fpsText.isEmpty {
                            Text(reference?.videoInfo?.fps.formatted(.number.grouping(.never).precision(.fractionLength(0...3))) ?? "—")
                                .foregroundStyle(.white.opacity(0.5))
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("Video frames per second")
                    .help("Original FPS when empty; enter 1–120 to override")
                    .onSubmit(commitFPS)
                    .onChange(of: fpsFocused) { _, focused in if !focused { commitFPS() } }
                    .onChange(of: model.videoFPS) { _, _ in syncFPS() }
                    .onAppear(perform: syncFPS)
                    .onDisappear(perform: commitFPS)
            }
            VStack(alignment: .leading, spacing: 12) {
                label("Resolution (px)")
                HStack(spacing: 0) {
                    Text(reference?.videoInfo?.width.formatted(.number.grouping(.never)) ?? "—").frame(width: 61.5)
                    Color(white: 34/255).frame(width: 1, height: 39)
                    Text(reference?.videoInfo?.height.formatted(.number.grouping(.never)) ?? "—").frame(width: 61.5)
                }.frame(width: 124, height: 39).foregroundStyle(.white.opacity(0.5))
                    .background(Color(white: 24/255), in: RoundedRectangle(cornerRadius: 8))
                    .help("Video resolution is preserved")
            }
        }.font(AiruStyle.text(13)).foregroundStyle(.white)
    }
    private func syncFPS() {
        fpsText = model.videoFPS.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? ""
    }
    private func commitFPS() {
        let text = fpsText.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: Double?
        if text.isEmpty { value = nil }
        else {
            guard let number = Double(text.replacingOccurrences(of: ",", with: ".")), number.isFinite, (1...120).contains(number) else {
                model.alert = AiruError("invalidFPS", "FPS must be between 1 and 120")
                syncFPS()
                return
            }
            value = number
        }
        if value != model.videoFPS { model.setVideoFPS(value) }
    }
    private func label(_ text: String) -> some View {
        Text(text).font(AiruStyle.text(13)).foregroundStyle(.white.opacity(0.5)).frame(height: 10)
    }
}
