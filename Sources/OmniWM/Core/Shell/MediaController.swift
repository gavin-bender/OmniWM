// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ImageIO
import Synchronization

enum ShellMediaCommand: Equatable, Sendable {
    case play
    case pause
    case stop
    case toggle
    case next
    case previous
    case seek(seconds: Double)
    case shuffle
    case `repeat`
    case open

    init?(words: [String]) {
        switch words {
        case ["play"]: self = .play
        case ["pause"]: self = .pause
        case ["stop"]: self = .stop
        case ["toggle"]: self = .toggle
        case ["next"]: self = .next
        case ["previous"]: self = .previous
        case ["shuffle"]: self = .shuffle
        case ["repeat"]: self = .repeat
        case ["open"]: self = .open
        case let words where words.count == 2 && words[0] == "seek":
            guard let seconds = Double(words[1]), seconds.isFinite, seconds >= 0 else { return nil }
            self = .seek(seconds: seconds)
        default: return nil
        }
    }

    var adapterLine: String? {
        switch self {
        case .play: "play"
        case .pause: "pause"
        case .stop: "stop"
        case .toggle: "toggle"
        case .next: "next"
        case .previous: "previous"
        case let .seek(seconds): "seek \(seconds)"
        case .shuffle: "shuffle"
        case .repeat: "repeat"
        case .open: nil
        }
    }

    var mediaKey: Int32? {
        switch self {
        case .play,
             .pause,
             .toggle: 16
        case .next: 17
        case .previous: 18
        case .stop,
             .seek,
             .shuffle,
             .repeat,
             .open: nil
        }
    }
}

struct ShellMedia: Equatable, Sendable {
    enum Repeat: Int, Sendable {
        case off = 1
        case one
        case all

        var name: String {
            switch self {
            case .off: "off"
            case .one: "one"
            case .all: "all"
            }
        }
    }

    var title = ""
    var compactTitle: String?
    var musicTitle: String?
    var isVideo: Bool?
    var artist = ""
    var album = ""
    var app = ""
    var bundle = ""
    var pid: Int32 = 0
    // MediaRemote can report a WebKit helper instead of the app that owns playback.
    var ownerPID: Int32?
    var playing = false
    var duration: Double?
    var elapsed: Double?
    var rate = 0.0
    var sampledAt = 0.0
    var artwork: String?
    var artworkAspectRatio: Double?
    var shuffle: Bool?
    var repeatMode: Repeat?

    func write(into writer: inout ShellValueWriter) {
        writer.map(17)
        writer.key("title")
        writer.string(title)
        writer.key("compactTitle")
        compactTitle.map { writer.string($0) } ?? writer.null()
        writer.key("musicTitle")
        musicTitle.map { writer.string($0) } ?? writer.null()
        writer.key("artist")
        writer.string(artist)
        writer.key("album")
        writer.string(album)
        writer.key("app")
        writer.string(app)
        writer.key("bundle")
        writer.string(bundle)
        writer.key("pid")
        writer.number(Double(pid))
        writer.key("playing")
        writer.bool(playing)
        writer.key("duration")
        duration.map { writer.number($0) } ?? writer.null()
        writer.key("elapsed")
        elapsed.map { writer.number($0) } ?? writer.null()
        writer.key("rate")
        writer.number(rate)
        writer.key("sampledAt")
        writer.number(sampledAt)
        writer.key("artwork")
        artwork.map { writer.string($0) } ?? writer.null()
        writer.key("artworkAspectRatio")
        artworkAspectRatio.map { writer.number($0) } ?? writer.null()
        writer.key("shuffle")
        shuffle.map { writer.bool($0) } ?? writer.null()
        writer.key("repeatMode")
        repeatMode.map { writer.string($0.name) } ?? writer.null()
    }
}

struct MediaAdapterLine: Sendable {
    let media: ShellMedia?
    let artworkId: String?
    let artwork: CGImage?
    let artworkData: Data?
    let sourcePID: Int32
}

final class MediaAdapterReader: Sendable {
    private let pending = Mutex(Data())
    private let deliver: @Sendable (MediaAdapterLine?) -> Void

    init(deliver: @escaping @Sendable (MediaAdapterLine?) -> Void) {
        self.deliver = deliver
    }

    func consume(_ data: Data) {
        let lines = pending.withLock { pending -> [Data] in
            pending.append(data)
            var lines: [Data] = []
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                lines.append(Data(pending[pending.startIndex ..< newline]))
                pending.removeSubrange(pending.startIndex ... newline)
            }
            return lines
        }
        for line in lines {
            if let parsed = Self.parse(line) {
                deliver(parsed)
            }
        }
    }

    func finish() {
        deliver(nil)
    }

    static func parse(_ line: Data) -> MediaAdapterLine? {
        let object: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
            object = parsed
        } catch {
            Log.shell.error("The Now Playing adapter wrote a line that is not JSON: \(error)")
            return nil
        }
        let pid = (object["pid"] as? NSNumber)?.int32Value ?? 0
        let title = object["title"] as? String ?? ""
        var media = ShellMedia()
        media.title = title
        switch (object["mediaType"] as? NSNumber)?.intValue {
        case 1: media.isVideo = false
        case 2: media.isVideo = true
        default:
            switch object["mediaType"] as? String {
            case "kMRMediaRemoteNowPlayingInfoTypeAudio": media.isVideo = false
            case "kMRMediaRemoteNowPlayingInfoTypeVideo": media.isVideo = true
            default: break
            }
        }
        media.artist = object["artist"] as? String ?? ""
        media.album = object["album"] as? String ?? ""
        media.pid = pid
        media.playing = object["playing"] as? Bool ?? false
        media.duration = (object["duration"] as? NSNumber)?.doubleValue
        media.elapsed = (object["elapsed"] as? NSNumber)?.doubleValue
        media.rate = (object["rate"] as? NSNumber)?.doubleValue ?? (media.playing ? 1 : 0)
        media.sampledAt = (object["sampledAt"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970
        media.shuffle = (object["shuffle"] as? NSNumber).flatMap { 1 ... 3 ~= $0.intValue ? $0.intValue > 1 : nil }
        media.repeatMode = (object["repeat"] as? NSNumber).flatMap { ShellMedia.Repeat(rawValue: $0.intValue) }
        let artworkId = object["artworkId"] as? String
        let bytes = (object["artwork"] as? String).flatMap { Data(base64Encoded: $0) }
        let artwork = bytes.flatMap { thumbnail($0, limit: 256) }
        // Players can retain a title and cover after stopping or reaching the end of a track.
        let ended = !media.playing && media.duration.map { $0 > 0 && (media.elapsed ?? 0) >= $0 } == true
        let noPlayer = pid == 0 && (title.isEmpty || (object["pid"] != nil && !media.playing))
        let inactive = object["stopped"] as? Bool == true || ended || noPlayer
        return MediaAdapterLine(
            media: inactive ? nil : media, artworkId: artworkId, artwork: artwork,
            artworkData: bytes.flatMap { $0.count <= 16 * 1024 * 1024 ? $0 : nil }, sourcePID: pid
        )
    }

    static func thumbnail(_ data: Data, limit: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary)
    }
}

@MainActor
final class MediaController {
    struct Adapter: Sendable {
        let executable: URL
        let arguments: [String]
    }

    private static let restartLimit = 3
    private static let artworkPrefix = "media/"

    private let adapter: Adapter?
    private var process: Process?
    private var input: FileHandle?
    private var generation = 0
    private var restarts = 0

    @MainActor
    final class Subscription {
        private weak var controller: MediaController?
        private let id: UUID

        fileprivate init(_ controller: MediaController, id: UUID) {
            self.controller = controller
            self.id = id
        }

        func cancel() {
            controller?.removeSubscriber(id)
            controller = nil
        }

        isolated deinit { cancel() }
    }

    private var subscribers: [UUID: @MainActor (ShellMedia?) -> Void] = [:]
    var listening: Bool { !subscribers.isEmpty }
    private var pendingClear: Task<Void, Never>?
    private var titleTask: Task<Void, Never>?
    private struct TitleKey: Equatable {
        let pid: Int32
        let title: String
        let artist: String
        let album: String

        init(_ media: ShellMedia) {
            pid = media.ownerPID ?? media.pid
            title = media.title
            artist = media.artist
            album = media.album
        }
    }

    private struct DismissedTrack {
        let track: TitleKey
        var awaitingStop: Bool
    }

    private let summarize: @MainActor (String) async -> String?
    private var dismissedTrack: DismissedTrack?
    private var summarySource: TitleKey?
    private var savedTitle: String?
    private var artwork: (id: String, image: CGImage, bytes: Data?, track: TitleKey?)?
    private(set) var media: ShellMedia?
    private let resolveOwner: @MainActor (Int32) -> MediaProcessOwner?

    init(
        adapter: Adapter? = MediaController.bundledAdapter(),
        resolveOwner: @escaping @MainActor (Int32) -> MediaProcessOwner? = MediaProcessOwner.resolve,
        summarize: @escaping @MainActor (String) async -> String? = MediaBarTitle.summarize
    ) {
        self.adapter = adapter
        self.resolveOwner = resolveOwner
        self.summarize = summarize
    }

    static func bundledAdapter() -> Adapter? {
        guard let script = Bundle.module.url(forResource: "now-playing", withExtension: "pl") else { return nil }
        let library = [Bundle.main.privateFrameworksURL, Bundle.main.executableURL?.deletingLastPathComponent()]
            .compactMap { $0?.appendingPathComponent("libOmniWMNowPlaying.dylib") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let library else { return nil }
        return Adapter(executable: URL(fileURLWithPath: "/usr/bin/perl"), arguments: [script.path, library.path])
    }

    func bitmap(_ id: String) -> CGImage? {
        guard let artwork, id == Self.artworkPrefix + artwork.id else { return nil }
        return artwork.image
    }

    // Both wallpaper surfaces must reject videos, unrelated players and stale WebKit helpers.
    func kasetOwner(of item: ShellMedia) -> Int32? {
        guard item.bundle == "com.sertacozercan.Kaset", item.isVideo != true,
              let owner = resolveOwner(item.pid), owner.pid == item.ownerPID, owner.bundle == item.bundle
        else { return nil }
        return owner.pid
    }

    // Keep only the encoded source for late subscribers. The caller owns the larger decoded image.
    func presentationArtwork(for item: ShellMedia) async -> CGImage? {
        guard let id = item.artwork, let cached = artwork, id == Self.artworkPrefix + cached.id,
              cached.track == TitleKey(item) else { return nil }
        guard let bytes = cached.bytes else { return cached.image }
        let generation = generation
        let image = await Self.decodePresentation(bytes)
        guard !Task.isCancelled, generation == self.generation, let current = media,
              current.artwork == id, TitleKey(current) == TitleKey(item) else { return nil }
        return image ?? cached.image
    }

    @concurrent private static func decodePresentation(_ bytes: Data) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return MediaAdapterReader.thumbnail(bytes, limit: 1024)
    }

    // Subscribe to changes and read media for the current snapshot, without a reentrant callback.
    func subscribe(_ changed: @escaping @MainActor (ShellMedia?) -> Void) -> Subscription {
        let id = UUID()
        subscribers[id] = changed
        if subscribers.count == 1 {
            restarts = 0
            launch()
        }
        return Subscription(self, id: id)
    }

    private func removeSubscriber(_ id: UUID) {
        guard subscribers.removeValue(forKey: id) != nil, !listening else { return }
        terminate()
        artwork = nil
        titleTask?.cancel()
        titleTask = nil
        summarySource = nil
        savedTitle = nil
        media = nil
    }

    private func notify(_ value: ShellMedia?) {
        for id in Array(subscribers.keys) { subscribers[id]?(value) }
    }

    func refreshSnapshot() {
        do {
            try input?.write(contentsOf: Data("snapshot\n".utf8))
        } catch {
            Log.shell.error("The Now Playing adapter could not refresh its snapshot: \(error)")
        }
    }

    func perform(_ command: ShellMediaCommand) {
        if command == .open {
            if let pid = media?.ownerPID ?? media?.pid, pid > 0 {
                NSRunningApplication(processIdentifier: pid)?.activate()
            }
            return
        }
        if command == .stop, media == nil { return }
        defer {
            if command == .stop, let media {
                dismissedTrack = DismissedTrack(track: TitleKey(media), awaitingStop: media.playing)
                pendingClear?.cancel()
                pendingClear = nil
                publish(nil)
            }
        }
        if let input, let line = command.adapterLine {
            do {
                try input.write(contentsOf: Data((line + "\n").utf8))
                return
            } catch {
                Log.shell.error("The media command \(line) did not reach the Now Playing adapter: \(error)")
            }
        }
        if let key = command.mediaKey {
            Self.postMediaKey(key)
        }
    }

    private func launch() {
        guard let adapter, process == nil else { return }
        generation += 1
        let generation = generation
        let process = Process()
        process.executableURL = adapter.executable
        process.arguments = adapter.arguments
        let input = Pipe()
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            Log.shell
                .error("The Now Playing adapter's input could not refuse SIGPIPE: \(String(cString: strerror(errno)))")
            return
        }
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let reader = MediaAdapterReader { [weak self] line in
            guard let controller = self else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let line {
                        controller.received(line, generation: generation)
                    } else {
                        controller.finished(generation: generation)
                    }
                }
            }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                reader.finish()
            } else {
                reader.consume(data)
            }
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            Log.shell.error("The Now Playing adapter did not start: \(error)")
            return
        }
        self.process = process
        self.input = input.fileHandleForWriting
    }

    private func terminate() {
        pendingClear?.cancel()
        pendingClear = nil
        generation += 1
        if let input {
            do {
                try input.close()
            } catch {
                Log.shell.error("Closing the Now Playing adapter's input failed: \(error)")
            }
        }
        input = nil
        process?.terminate()
        process = nil
    }

    private func received(_ line: MediaAdapterLine, generation: Int) {
        guard generation == self.generation else { return }
        // The adapter may send the bytes before the title, then only the artwork ID on resume.
        if let id = line.artworkId, let image = line.artwork {
            artwork = (id, image, line.artworkData, artwork?.id == id ? artwork?.track : nil)
        }
        let owner = resolveOwner(line.sourcePID)
        guard var media = line.media, !media.title.isEmpty else {
            dismissedTrack?.awaitingStop = false
            if let previous = self.media?.ownerPID, owner?.pid != previous {
                pendingClear?.cancel()
                pendingClear = nil
                publish(nil)
                return
            }
            // Coalesce a brief empty snapshot between a pause and its replacement metadata.
            if self.media != nil, pendingClear == nil {
                pendingClear = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self else { return }
                    self.pendingClear = nil
                    self.publish(nil)
                }
            }
            return
        }
        media.ownerPID = owner?.pid
        media.app = owner?.name ?? ""
        media.bundle = owner?.bundle ?? ""
        let track = TitleKey(media)
        if let dismissedTrack {
            // A player can keep reporting the dismissed item after stopping.
            guard media.playing else {
                self.dismissedTrack?.awaitingStop = false
                return
            }
            guard track != dismissedTrack.track || !dismissedTrack.awaitingStop else { return }
            self.dismissedTrack = nil
        }
        pendingClear?.cancel()
        pendingClear = nil
        if let cached = artwork,
           line.artworkId.map({ $0 == cached.id }) ?? (cached.track == track) {
            artwork?.track = track
            media.artwork = Self.artworkPrefix + cached.id
            media.artworkAspectRatio = Double(cached.image.width) / Double(cached.image.height)
        } else {
            artwork?.track = nil
        }
        publish(media)
    }

    private func finished(generation: Int) {
        guard generation == self.generation else { return }
        process = nil
        input = nil
        guard listening else { return }
        restarts += 1
        if restarts <= Self.restartLimit {
            launch()
        } else {
            Log.shell
                .error(
                    "The Now Playing adapter stopped \(Self.restartLimit) times; media stays off until it is read again"
                )
            artwork = nil
            publish(nil)
        }
    }

    private func publish(_ media: ShellMedia?) {
        var media = media
        // Now Playing can briefly clear the item or omit its video metadata during transport changes.
        if let item = media, !item.title.isEmpty {
            let key = TitleKey(item)
            let video = item.isVideo ?? (item.album.isEmpty && (item.artworkAspectRatio ?? 0) > 1.2)
            if key != summarySource {
                titleTask?.cancel()
                summarySource = nil
                savedTitle = nil
                if video, !MediaBarTitle.fits(item.title) {
                    summarySource = key
                    titleTask = Task { [weak self, summarize] in
                        guard let label = await summarize(key.title), !Task.isCancelled,
                              let self, self.summarySource == key else { return }
                        self.savedTitle = label
                        if var current = self.media, TitleKey(current) == key {
                            current.compactTitle = label
                            self.media = current
                            self.notify(current)
                        }
                    }
                }
            }
            if summarySource != key, !video {
                media?.musicTitle = MediaBarTitle.withoutMusicQualifiers(item.title)
            }
            media?.compactTitle = savedTitle
        }
        guard media != self.media else { return }
        self.media = media
        notify(media)
    }

    private static func postMediaKey(_ key: Int32) {
        for state: Int32 in [0xA, 0xB] {
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state) << 8),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: Int((key << 16) | (state << 8)),
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
