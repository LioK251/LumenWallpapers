import Foundation

struct WallpaperAgentConfiguration: Codable, Equatable {
    let wallpaper: Wallpaper
    let display: String
    let isPlaying: Bool
    let reduceQualityOnBattery: Bool
    let pauseOnFullscreen: Bool
    let pauseOnHighCPU: Bool
    let retinaRendering: Bool
    var playbackSpeed: Double = 1.0
    var videoScaleMode: VideoScaleMode = .fill
    var sessionID: String? = nil

    init(
        wallpaper: Wallpaper,
        display: String,
        isPlaying: Bool,
        reduceQualityOnBattery: Bool,
        pauseOnFullscreen: Bool,
        pauseOnHighCPU: Bool,
        retinaRendering: Bool,
        playbackSpeed: Double = 1.0,
        videoScaleMode: VideoScaleMode = .fill,
        sessionID: String? = nil
    ) {
        self.wallpaper = wallpaper
        self.display = display
        self.isPlaying = isPlaying
        self.reduceQualityOnBattery = reduceQualityOnBattery
        self.pauseOnFullscreen = pauseOnFullscreen
        self.pauseOnHighCPU = pauseOnHighCPU
        self.retinaRendering = retinaRendering
        self.playbackSpeed = playbackSpeed
        self.videoScaleMode = videoScaleMode
        self.sessionID = sessionID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        wallpaper = try container.decode(Wallpaper.self, forKey: .wallpaper)
        display = try container.decode(String.self, forKey: .display)
        isPlaying = try container.decode(Bool.self, forKey: .isPlaying)
        reduceQualityOnBattery = try container.decode(Bool.self, forKey: .reduceQualityOnBattery)
        pauseOnFullscreen = try container.decode(Bool.self, forKey: .pauseOnFullscreen)
        pauseOnHighCPU = try container.decode(Bool.self, forKey: .pauseOnHighCPU)
        retinaRendering = try container.decode(Bool.self, forKey: .retinaRendering)
        playbackSpeed = try container.decodeIfPresent(Double.self, forKey: .playbackSpeed) ?? 1.0
        videoScaleMode = try container.decodeIfPresent(VideoScaleMode.self, forKey: .videoScaleMode) ?? .fill
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
    }

    var canAnimate: Bool {
        sessionID != nil && isPlaying && wallpaper.kind != .image
    }

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumenWallpapers/agent.json")
    }

    func save() throws {
        let url = Self.fileURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func load(from url: URL = fileURL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}
