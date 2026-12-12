import AppKit
import AiruCore
import Observation
import UniformTypeIdentifiers

public enum CompressionProfile: String, CaseIterable, Codable, Sendable {
    case airy = "Airy", superlight = "Superlight"
    public var minimumScore: Double { self == .airy ? 90 : 80 }
}

public enum MediaGroup: String, CaseIterable, Sendable {
    case videos = "Videos", images = "Images"
    public var isVideo: Bool { self == .videos }
}

public enum ApplicationMode: String, CaseIterable, Sendable { case compress = "Compress", upscale = "Upscale" }

@MainActor @Observable public final class ImageJobViewModel: Identifiable {
    public let id = UUID()
    public let sourceURL: URL
    let importedFileSize: Int64?
    public internal(set) var videoInfo: VideoInfo?
    public internal(set) var videoResult: VideoResult?
    var requestedVideoScale: Double?
    var requestedVideoWidth: Int?
    var requestedVideoHeight: Int?
    var requestedFPS: Double?
    var requestedVideoContainer: VideoContainer = .mp4
    var importOrder = 0
    public var isVideo: Bool { VideoInfo.extensions.contains(sourceURL.pathExtension.lowercased()) }
    public var hasResult: Bool { result != nil || videoResult != nil }
    public var participatesInQueue: Bool { status != .completed && (info != nil || videoInfo != nil || isBusy) }
    public var sourceSize: Int64? { videoInfo?.fileSize ?? info?.fileSize ?? importedFileSize }
    public var resultLabel: String? { videoResult?.fileExtension.uppercased() ?? result?.selectedFormat.label }
    public internal(set) var info: ImageInfo?
    public internal(set) var result: CompressionResult?
    public internal(set) var status: ProcessingStatus = .queued
    public internal(set) var progress: Double = 0
    public internal(set) var requestedProfile: CompressionProfile
    public internal(set) var requestedFormat: OutputFormat
    public internal(set) var exportedURL: URL?
    public internal(set) var error: AiruError?
    public internal(set) var destinationOverride: URL?
    var requestedUpscale: Int?
    var requestedResize: ResizeOptions?
    var compressionRequested = false
    var followsDefaultFormat = true
    var generation = UUID()
    var resetRevision = 0
    let sourceAccess: ScopedURL
    var destinationAccess: ScopedURL?
    init(source: URL, format: OutputFormat, profile: CompressionProfile = .superlight) {
        requestedProfile = profile
        importedFileSize = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        sourceURL = source; requestedFormat = format; sourceAccess = ScopedURL(source)
    }
    public var filename: String { sourceURL.lastPathComponent }
    public var revealURL: URL { exportedURL ?? sourceURL }
    public var progressPercentage: Int {
        guard progress.isFinite else { return 0 }
        // Only a received, verified result can finish compression.
        return min(!hasResult ? 99 : 100, max(0, Int((min(1, max(0, progress)) * 100).rounded(.down))))
    }
    public var canUseJPEG: Bool { info?.hasTransparency == false }
    public var canExport: Bool { hasResult && [.ready, .completed, .failed, .cancelled].contains(status) }
    public var canReset: Bool { hasResult && !isBusy }
    public var canCompress: Bool { (info != nil || videoInfo != nil) && !hasResult && [.ready, .failed, .cancelled].contains(status) }
    public var isBusy: Bool { [.queued, .analyzing, .optimizing, .exporting].contains(status) }
    public var outputFormatLabel: String {
        if isVideo { return videoResult?.fileExtension.uppercased() ?? requestedVideoContainer.label }
        if requestedFormat == .auto { return result.map { "Auto · \($0.selectedFormat.label)" } ?? "Auto" }
        return requestedFormat.label
    }
}

@MainActor @Observable public final class CompressionViewModel {
    public var mode: ApplicationMode = .compress
    public let workflow: ApplicationMode
    public private(set) var upscaleFactor = 2
    public private(set) var compressionUpscaleFactor: Int?
    private var upscaleWorkspace: CompressionViewModel?
    public var activeWorkspace: CompressionViewModel {
        guard workflow == .compress && mode == .upscale else { return self }
        if let upscaleWorkspace { return upscaleWorkspace }
        let workspace = CompressionViewModel(service: service, destinations: destinations, concurrencyLimit: 1, workflow: .upscale, clipboardDirectory: clipboardDirectory)
        upscaleWorkspace = workspace
        return workspace
    }
    public private(set) var selectedGroup: MediaGroup?
    public var hasMixedMedia: Bool { jobs.contains(where: { $0.isVideo }) && jobs.contains(where: { !$0.isVideo }) }
    public var operationJobs: [ImageJobViewModel] {
        guard let selectedGroup else { return jobs }
        return jobs(in: selectedGroup)
    }
    public func jobs(in group: MediaGroup) -> [ImageJobViewModel] {
        jobs.filter { $0.isVideo == group.isVideo }.sorted { $0.importOrder < $1.importOrder }
    }
    public func selectGroup(_ group: MediaGroup?) {
        guard !isCompressing else { return }
        selectedGroup = group
    }
    public func removeGroup(_ group: MediaGroup) {
        guard !isCompressing else { return }
        for job in jobs(in: group) { remove(job) }
    }
    public func revealGroup(_ group: MediaGroup) {
        let urls = jobs(in: group).map(\.revealURL)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
    private let clipboardDirectory: URL
    private var clipboardImports: [UUID: Task<Void, Never>] = [:]
    private var importedImagesBefore = false
    private var importCounter = 0
    private var sequenceTask: Task<Void, Never>?
    private var sequenceGeneration = UUID()
    private var sequenceJobs: Set<UUID> = []
    public private(set) var videoProfile: CompressionProfile = .airy
    public private(set) var videoScale: Double?
    public var videoResize: ResizeOptions? {
        if let videoScale { return .scale(videoScale) }
        if let videoWidth, let videoHeight { return .resolution(width: videoWidth, height: videoHeight) }
        return nil
    }
    public private(set) var videoWidth: Int?
    public private(set) var videoHeight: Int?
    public private(set) var videoFPS: Double?
    public private(set) var videoContainer: VideoContainer = .mp4
    public var settingsAreVideo: Bool { selectedGroup?.isVideo ?? jobs.filter { $0.participatesInQueue }.min(by: { $0.importOrder < $1.importOrder })?.isVideo ?? jobs.max(by: { $0.importOrder < $1.importOrder })?.isVideo ?? false }
    public var currentProfile: CompressionProfile { settingsAreVideo ? videoProfile : defaultProfile }
    public private(set) var jobs: [ImageJobViewModel] = []
    public private(set) var isPresentingImportAnalysis = false
    private var importAnalysisTask: Task<Void, Never>?
    public private(set) var defaultProfile: CompressionProfile = .superlight
    public private(set) var defaultFormat: OutputFormat = .avif
    public private(set) var defaultResize: ResizeOptions?
    public var alert: AiruError?
    public let destinations: ExportDestinationManager
    private let service: CompressionService
    private let concurrencyLimit: Int
    private var running: [UUID: (UUID, Task<Void, Never>)] = [:]
    private var exports: [UUID: Task<Void, Never>] = [:]
    private var pendingExports: [UUID] = []
    public init(service: CompressionService = .bundled(), destinations: ExportDestinationManager? = nil, concurrencyLimit: Int = 2, workflow: ApplicationMode = .compress, clipboardDirectory: URL? = nil) {
        self.clipboardDirectory = clipboardDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Airu/Clipboard", isDirectory: true)
        self.workflow = workflow; mode = workflow
        self.service = service; self.destinations = destinations ?? ExportDestinationManager()
        self.concurrencyLimit = max(1, min(4, concurrencyLimit))
    }
    public var isBusy: Bool { jobs.contains { $0.isBusy } }
    public var hasReadyFiles: Bool { operationJobs.contains { $0.status != .completed && ($0.canCompress || $0.canExport) } }
    public var isCompressing: Bool { sequenceTask != nil || jobs.contains { $0.isBusy && ($0.compressionRequested || $0.status == .exporting) } }
    public var canResetAll: Bool { !isCompressing && operationJobs.contains { $0.canReset } }
    public var allCompleted: Bool { !operationJobs.isEmpty && operationJobs.allSatisfy { $0.status == .completed } }
    public var canUseJPEG: Bool {
        let pending = jobs.filter { $0.status != .completed && !$0.isVideo }
        return !pending.isEmpty && pending.allSatisfy { $0.canUseJPEG }
    }
    public var batchProgress: Double {
        jobs.isEmpty ? 0 : jobs.reduce(0) { $0 + ($1.status == .completed ? 1 : $1.progress) } / Double(jobs.count)
    }
    public static var importTypes: [UTType] {
        [.movie, .video, .mpeg4Movie, .quickTimeMovie] + [UTType(filenameExtension: "mkv"), UTType(filenameExtension: "webm")].compactMap { $0 } + [.jpeg, .png] + [UTType.heic, UTType.webP].filter { type in
            (CGImageSourceCopyTypeIdentifiers() as? [String] ?? []).contains(type.identifier)
        }
    }
    @discardableResult public func pasteImages(from pasteboard: NSPasteboard = .general) -> Bool {
        if activeWorkspace !== self { return activeWorkspace.pasteImages(from: pasteboard) }
        guard let payload = ClipboardImageImporter.read(pasteboard) else { return false }
        switch payload {
        case .files(let urls): importFiles(urls)
        case .image(let data):
            let id = UUID(), directory = clipboardDirectory
            clipboardImports[id] = Task { [weak self] in
                guard let self else { return }
                defer { self.clipboardImports[id] = nil }
                let worker = Task.detached(priority: .userInitiated) { try ClipboardImageImporter.store(data, in: directory) }
                do {
                    let url = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    try Task.checkCancellation()
                    self.importFiles([url])
                } catch {
                    let error = AiruError.wrapping(error)
                    if error.code != "cancelled" { self.alert = error }
                }
            }
        }
        return true
    }
    public func importFiles(_ urls: [URL], showAnalysisScreen: Bool = false) {
        if activeWorkspace !== self { activeWorkspace.importFiles(urls, showAnalysisScreen: showAnalysisScreen); return }
        var identities = Set(jobs.map { $0.sourceURL.resolvingSymlinksInPath().standardizedFileURL.path })
        let images = jobs.filter { !$0.isVideo }
        let hasNewImages = urls.contains {
            $0.isFileURL && !VideoInfo.extensions.contains($0.pathExtension.lowercased()) &&
                !identities.contains($0.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        if workflow == .compress && hasNewImages &&
            ((!images.isEmpty && images.allSatisfy { $0.status == .completed }) || (images.isEmpty && importedImagesBefore)) {
            // A finished batch must not resize the next batch. Completed jobs keep
            // their own options/results; explicit Upscale workspace factors remain.
            defaultResize = nil
            compressionUpscaleFactor = nil
        }
        var imported: [ImageJobViewModel] = []
        for url in urls where url.isFileURL {
            let source = url.standardizedFileURL
            guard identities.insert(source.resolvingSymlinksInPath().path).inserted else { continue }
            if workflow == .upscale && VideoInfo.extensions.contains(source.pathExtension.lowercased()) {
                alert = AiruError("videoUpscaleUnsupported", "Add videos to Compress; AI upscaling supports images only")
                continue
            }
            let job = ImageJobViewModel(source: source, format: defaultFormat, profile: defaultProfile)
            job.importOrder = importCounter; importCounter += 1
            job.requestedVideoScale = videoScale
            job.requestedVideoWidth = videoWidth; job.requestedVideoHeight = videoHeight
            job.requestedFPS = videoFPS
            job.requestedVideoContainer = videoContainer
            if job.isVideo { job.requestedProfile = videoProfile }
            job.requestedResize = defaultResize
            job.requestedUpscale = workflow == .upscale ? upscaleFactor : compressionUpscaleFactor
            imported.append(job)
        }
        if imported.contains(where: { !$0.isVideo }) { importedImagesBefore = true }
        jobs.insert(contentsOf: imported, at: 0)
        if showAnalysisScreen && !imported.isEmpty { presentImportAnalysis(for: Set(imported.map(\.id))) }
        schedule()
    }
    private func presentImportAnalysis(for ids: Set<UUID>) {
        importAnalysisTask?.cancel()
        isPresentingImportAnalysis = true
        importAnalysisTask = Task { [weak self] in
            do {
                // Real metadata analysis runs concurrently; this only holds its presentation.
                try await Task.sleep(for: .seconds(3))
                guard let self else { return }
                while self.jobs.contains(where: { ids.contains($0.id) && [.queued, .analyzing].contains($0.status) }) {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(25))
                }
                try Task.checkCancellation()
                self.isPresentingImportAnalysis = false
                self.importAnalysisTask = nil
            } catch { /* A later drop or shutdown owns presentation cleanup. */ }
        }
    }
    public func browseFiles() {
        if activeWorkspace !== self { activeWorkspace.browseFiles(); return }
        let panel = NSOpenPanel()
        panel.title = "Add files to Airu"; panel.prompt = "Add Files"
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Self.importTypes
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            self?.importFiles(panel.urls)
        }
    }
    public func remove(_ job: ImageJobViewModel) {
        if job.isBusy { job.status = .cancelled }
        job.generation = UUID(); running[job.id]?.1.cancel(); exports[job.id]?.cancel()
        pendingExports.removeAll { $0 == job.id }
        jobs.removeAll { $0.id == job.id }
        if let group = selectedGroup, jobs(in: group).isEmpty { selectedGroup = nil }
        schedule()
    }
    public func setFormat(_ format: OutputFormat, for job: ImageJobViewModel) {
        guard !job.isVideo, format != .jpeg || job.canUseJPEG else { return }
        job.followsDefaultFormat = false
        reprepare(job, format: format)
    }
    public func reset(_ job: ImageJobViewModel) {
        guard jobs.contains(where: { $0.id == job.id }), job.canReset else { return }
        job.generation = UUID()
        job.resetRevision += 1
        job.result = nil; job.videoResult = nil; job.videoInfo = nil; job.exportedURL = nil; job.error = nil; job.info = nil
        job.progress = 0; job.compressionRequested = false
        job.requestedFormat = defaultFormat; job.requestedProfile = job.isVideo ? videoProfile : defaultProfile
        job.requestedVideoScale = videoScale
        job.requestedVideoWidth = videoWidth; job.requestedVideoHeight = videoHeight
        job.requestedFPS = videoFPS
        job.requestedVideoContainer = videoContainer
        job.followsDefaultFormat = true
        job.requestedResize = defaultResize
        job.requestedUpscale = workflow == .upscale ? upscaleFactor : compressionUpscaleFactor
        job.status = .queued
        // Revalidate the original; compression still waits for another Airufy click.
        schedule()
    }
    public func resetAll() {
        guard canResetAll else { return }
        for job in operationJobs where job.canReset { reset(job) }
    }
    public func setUpscaleFactor(_ factor: Int) {
        guard [2, 4].contains(factor), !isCompressing else { return }
        let selected: Int?
        if workflow == .upscale {
            guard upscaleFactor != factor else { return }
            upscaleFactor = factor
            selected = factor
        } else {
            compressionUpscaleFactor = compressionUpscaleFactor == factor ? nil : factor
            selected = compressionUpscaleFactor
            if selected != nil { defaultResize = nil }
        }
        for job in jobs where job.status != .completed && !job.isVideo {
            reprepare(job, format: job.requestedFormat, resize: selected != nil ? .some(nil) : nil, upscale: .some(selected))
        }
    }
    public func setDefaultResize(_ resize: ResizeOptions?) {
        do {
            try resize?.validate()
            for job in jobs where job.status != .completed && !job.isVideo {
                if let info = job.info { _ = try resize?.dimensions(width: info.width, height: info.height) }
            }
            if resize != nil { compressionUpscaleFactor = nil }
            defaultResize = resize
            for job in jobs where job.status != .completed && !job.isVideo {
                reprepare(job, format: job.requestedFormat, resize: .some(resize), upscale: resize != nil ? .some(nil) : nil)
            }
        } catch { alert = AiruError.wrapping(error) }
    }
    public func setDefaultFormat(_ format: OutputFormat) {
        guard format != .jpeg || canUseJPEG else { return }
        defaultFormat = format
        for job in jobs where !job.isVideo && job.followsDefaultFormat && job.status != .completed { reprepare(job, format: format) }
    }
    public func setDefaultProfile(_ profile: CompressionProfile) {
        if settingsAreVideo {
            guard !isCompressing else { return }
            videoProfile = profile
            for job in jobs where job.isVideo && job.status != .completed {
                job.requestedProfile = profile; job.videoResult = nil; job.exportedURL = nil
                if !job.isBusy { job.status = .ready }
            }
            return
        }
        defaultProfile = profile
        for job in jobs where job.status != .completed && !job.isVideo {
            reprepare(job, format: job.requestedFormat, profile: profile)
        }
    }
    public func setVideoContainer(_ container: VideoContainer) {
        guard !isCompressing, videoContainer != container else { return }
        videoContainer = container
        for job in jobs where job.isVideo && job.status != .completed {
            job.requestedVideoContainer = container; job.videoResult = nil; job.exportedURL = nil
            if !job.isBusy { job.status = .ready }
        }
    }
    public func setVideoResize(_ resize: ResizeOptions?) {
        guard !isCompressing else { return }
        guard let resize else { setVideoResolution(width: nil, height: nil); return }
        switch resize {
        case .resolution(let width, let height, _): setVideoResolution(width: width, height: height)
        case .scale(let percent):
            do {
                let options = VideoOptions(scale: percent)
                try options.validate()
                for job in jobs where job.isVideo && job.status != .completed {
                    if let info = job.videoInfo { _ = try options.dimensions(for: info) }
                }
            } catch { alert = AiruError.wrapping(error); return }
            videoScale = percent; videoWidth = nil; videoHeight = nil
            for job in jobs where job.isVideo && job.status != .completed {
                job.requestedVideoScale = percent; job.requestedVideoWidth = nil; job.requestedVideoHeight = nil
                job.videoResult = nil; job.exportedURL = nil; job.error = nil
                if !job.isBusy { job.status = .ready }
            }
        }
    }
    public func setVideoResolution(width: Int?, height: Int?) {
        guard !isCompressing else { return }
        do { try VideoOptions(width: width, height: height).validate() }
        catch { alert = AiruError.wrapping(error); return }
        videoScale = nil; videoWidth = width; videoHeight = height
        for job in jobs where job.isVideo && job.status != .completed {
            job.requestedVideoScale = nil
            job.requestedVideoWidth = width; job.requestedVideoHeight = height
            job.videoResult = nil; job.exportedURL = nil; job.error = nil
            if !job.isBusy { job.status = .ready }
        }
    }
    public func setVideoFPS(_ fps: Double?) {
        guard !isCompressing else { return }
        do { try VideoOptions(fps: fps).validate() } catch { alert = AiruError.wrapping(error); return }
        videoFPS = fps
        for job in jobs where job.isVideo && job.status != .completed {
            job.requestedFPS = fps; job.videoResult = nil; job.exportedURL = nil
            if !job.isBusy { job.status = .ready }
        }
    }
    private func reprepare(_ job: ImageJobViewModel, format: OutputFormat, profile: CompressionProfile? = nil, resize: ResizeOptions?? = nil, upscale: Int?? = nil) {
        let upscale = upscale ?? job.requestedUpscale
        let resize = resize ?? job.requestedResize
        let profile = profile ?? job.requestedProfile
        guard job.requestedUpscale != upscale || job.requestedResize != resize || job.requestedProfile != profile || job.requestedFormat != format || job.status == .failed || job.status == .cancelled else { return }
        running[job.id]?.1.cancel(); exports[job.id]?.cancel()
        pendingExports.removeAll { $0 == job.id }
        job.requestedProfile = profile
        job.requestedResize = resize
        job.requestedUpscale = upscale
        job.compressionRequested = false
        job.generation = UUID(); job.requestedFormat = format; job.result = nil; job.error = nil
        // Changing options does not invalidate metadata already read from the original.
        job.status = job.info == nil ? .queued : .ready
        job.progress = 0; job.exportedURL = nil
        schedule()
    }
    public func retry(_ job: ImageJobViewModel) {
        if job.canExport || job.canCompress { export(job) } else { reprepare(job, format: job.requestedFormat) }
    }
    private func contains(_ job: ImageJobViewModel, generation: UUID) -> Bool {
        jobs.contains { $0.id == job.id } && job.generation == generation
    }
    private func schedule() {
        for job in jobs where job.status == .queued && running[job.id] == nil && exports[job.id] == nil {
            guard running.count < concurrencyLimit else { break }
            let token = job.generation
            let service = service
            let task = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.running[job.id]?.0 == token { self.running[job.id] = nil }
                    self.schedule()
                }
                guard !Task.isCancelled, self.contains(job, generation: token) else { return }
                do {
                    job.status = .analyzing
                    if job.isVideo {
                        job.videoInfo = try await service.analyzeVideo(job.sourceURL)
                        try Task.checkCancellation()
                        guard self.contains(job, generation: token) else { return }
                        guard job.compressionRequested else { job.status = .ready; job.progress = 0; return }
                        job.status = .optimizing
                        let result = try await service.prepareVideo(job.sourceURL,
                            options: VideoOptions(profile: job.requestedProfile == .airy ? .airy : .superlight, fps: job.requestedFPS, container: job.requestedVideoContainer, width: job.requestedVideoWidth, height: job.requestedVideoHeight, scale: job.requestedVideoScale)) { [weak self, weak job] update in
                            await self?.receive(update, job: job, generation: token)
                        }
                        try Task.checkCancellation()
                        guard self.contains(job, generation: token) else { return }
                        job.videoResult = result; job.progress = 1; job.status = .ready
                        self.export(job); return
                    }
                    let info = try await service.analyze(job.sourceURL)
                    try Task.checkCancellation()
                    guard self.contains(job, generation: token) else { return }
                    job.info = info
                    if job.requestedFormat == .jpeg && info.hasTransparency {
                        if job.followsDefaultFormat {
                            job.requestedFormat = .auto; job.followsDefaultFormat = false
                        } else {
                            throw AiruError("transparencyUnsupported", "JPEG cannot preserve this image's transparency. Choose Auto, AVIF, WebP or PNG.")
                        }
                    }
                    // Import and format changes only validate metadata. Encoders run after Airufy.
                    guard job.compressionRequested else {
                        job.status = .ready; job.progress = 0
                        return
                    }
                    job.status = .optimizing
                    let result = try await service.prepare(job.sourceURL, format: job.requestedFormat, minimumScore: job.requestedProfile.minimumScore,
                                                           pngMode: job.requestedProfile == .superlight ? .superlight : .airy, resize: job.requestedResize, upscale: job.requestedUpscale) { [weak self, weak job] update in
                        await self?.receive(update, job: job, generation: token)
                    }
                    try Task.checkCancellation()
                    guard self.contains(job, generation: token) else { return }
                    job.result = result; job.info = result.source; job.progress = 1; job.status = .ready
                    self.export(job)
                } catch {
                    guard self.contains(job, generation: token) else { return }
                    let error = AiruError.wrapping(error)
                    job.error = error; job.status = error.code == "cancelled" ? .cancelled : .failed
                }
            }
            running[job.id] = (token, task)
        }
    }
    private func receive(_ update: ProgressUpdate, job: ImageJobViewModel?, generation: UUID) {
        guard let job, contains(job, generation: generation) else { return }
        // ready is published only after its matching result is received, never with a stale size.
        if update.status != .ready { job.status = update.status }
        if update.fraction.isFinite { job.progress = max(job.progress, min(1, max(0, update.fraction))) }
    }
    public func export(_ job: ImageJobViewModel) {
        guard jobs.contains(where: { $0.id == job.id }), exports[job.id] == nil, !pendingExports.contains(job.id) else { return }
        if job.canCompress {
            job.compressionRequested = true; job.status = .queued; job.progress = 0; job.error = nil
            schedule()
            return
        }
        guard job.canExport else { return }
        job.status = .exporting; job.progress = 1; job.error = nil
        pendingExports.append(job.id)
        scheduleExports()
    }
    private func scheduleExports() {
        while exports.count < concurrencyLimit, !pendingExports.isEmpty {
            let id = pendingExports.removeFirst()
            if let job = jobs.first(where: { $0.id == id }), job.status == .exporting { startExport(job) }
        }
    }
    private func startExport(_ job: ImageJobViewModel) {
        guard job.hasResult else { return }
        let token = job.generation
        job.status = .exporting; job.progress = 1; job.error = nil
        let folder = job.destinationOverride ?? destinations.defaultURL
        let access = ScopedURL(folder)
        let service = service
        exports[job.id] = Task { [weak self] in
            guard let self else { return }
            defer { self.exports[job.id] = nil; self.scheduleExports(); self.schedule(); withExtendedLifetime(access) {} }
            do {
                @MainActor func save(to folder: URL) async throws -> URL {
                    if let video = job.videoResult { return try await service.exportVideo(video, to: folder) }
                    guard let image = job.result else { throw AiruError("missingResult", "No prepared file") }
                    return try await service.export(image, to: folder)
                }
                let destination: URL
                do { destination = try await save(to: folder) }
                catch let error as AiruError where error.code == "authorizationRequired" {
                    let authorized = try await self.destinations.chooseFolder(startingAt: folder)
                    guard self.contains(job, generation: token) else { return }
                    job.destinationOverride = authorized; job.destinationAccess = ScopedURL(authorized)
                    destination = try await save(to: authorized)
                }
                try Task.checkCancellation()
                guard self.contains(job, generation: token) else { return }
                job.exportedURL = destination; job.status = .completed; job.progress = 1
            } catch {
                guard self.contains(job, generation: token) else { return }
                let error = AiruError.wrapping(error)
                if error.code == "userCancelled" { job.status = .ready; return }
                if ["cacheInvalid", "sourceChanged"].contains(error.code) { job.result = nil; job.videoResult = nil }
                job.error = error; job.status = error.code == "cancelled" ? .cancelled : .failed
            }
        }
    }
    public func exportAll() {
        if activeWorkspace !== self { activeWorkspace.exportAll(); return }
        if allCompleted { revealExports(); return }
        guard sequenceTask == nil else { return }
        let pending = operationJobs.filter { $0.participatesInQueue }.sorted { $0.importOrder < $1.importOrder }
        guard let first = pending.first else { return }
        let group = selectedGroup == nil ? Array(pending.prefix(while: { $0.isVideo == first.isVideo })) : pending
        let sequenceID = UUID(); sequenceGeneration = sequenceID
        sequenceJobs = Set(group.map(\.id))
        if first.canCompress || first.canExport { export(first) }
        sequenceTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.sequenceGeneration == sequenceID { self.sequenceTask = nil; self.sequenceJobs = [] } }
            for job in group {
                guard !Task.isCancelled, self.jobs.contains(where: { $0.id == job.id }) else { break }
                if job.id != first.id {
                    guard job.canCompress || job.canExport else { break }
                    self.export(job)
                }
                while self.jobs.contains(where: { $0.id == job.id }) && (job.isBusy || self.running[job.id] != nil || self.exports[job.id] != nil) {
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                }
                guard job.status == .completed else { break }
            }
        }
    }
    public func chooseDestination(for job: ImageJobViewModel? = nil) async {
        if activeWorkspace !== self { await activeWorkspace.chooseDestination(for: job); return }
        do {
            let url = try await destinations.chooseFolder(startingAt: job?.destinationOverride)
            if let job {
                guard jobs.contains(where: { $0.id == job.id }) else { return }
                job.destinationOverride = url; job.destinationAccess = ScopedURL(url)
            } else { try destinations.setDefault(url) }
        } catch let error as AiruError where error.code == "userCancelled" {}
        catch { alert = AiruError.wrapping(error) }
    }
    public func reveal(_ job: ImageJobViewModel) {
        NSWorkspace.shared.activateFileViewerSelecting([job.revealURL])
    }
    public func revealExports() {
        let urls = operationJobs.compactMap(\.exportedURL)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
    public func waitUntilIdle() async throws {
        if let upscaleWorkspace { try await upscaleWorkspace.waitUntilIdle() }
        while !clipboardImports.isEmpty || sequenceTask != nil || !running.isEmpty || !exports.isEmpty || !pendingExports.isEmpty || importAnalysisTask != nil { try Task.checkCancellation(); try await Task.sleep(for: .milliseconds(25)) }
    }
    public func cancelAll() {
        upscaleWorkspace?.cancelAll()
        stopWorkspace()
    }
    public func stopWorkspace() {
        for task in clipboardImports.values { task.cancel() }
        for job in jobs where sequenceJobs.contains(job.id) && job.status == .ready && !job.hasResult { job.status = .cancelled }
        sequenceJobs = []
        sequenceGeneration = UUID(); sequenceTask?.cancel(); sequenceTask = nil
        importAnalysisTask?.cancel(); importAnalysisTask = nil; isPresentingImportAnalysis = false
        // Prevent completion cleanup from scheduling queued work during shutdown.
        for job in jobs where job.status == .queued { job.status = .cancelled }
        for task in running.values { task.1.cancel() }
        for task in exports.values { task.cancel() }
        for id in pendingExports { jobs.first(where: { $0.id == id })?.status = .cancelled }
        pendingExports.removeAll()
    }
}

import ImageIO
extension OutputFormat {
    public var label: String {
        switch self { case .auto: "Auto"; case .avif: "AVIF"; case .webp: "WebP"; case .jpeg: "JPEG"; case .png: "PNG" }
    }
}
extension ImageFormat {
    public var label: String { self == .jpeg ? "JPEG" : (self == .webp ? "WebP" : rawValue.uppercased()) }
}
