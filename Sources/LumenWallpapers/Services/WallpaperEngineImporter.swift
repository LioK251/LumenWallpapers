import Foundation
import AVFoundation

struct WallpaperEngineProject: Decodable, Sendable {
    let title: String?
    let type: String?
    let file: String?
    let preview: String?
    let tags: [String]?
    let description: String?
}

struct WallpaperEngineVideoCandidate: Hashable, Sendable {
    let title: String
    let fileURL: URL
    let folderURL: URL
    let tags: [String]
}

struct WallpaperEngineSkippedProject: Hashable, Sendable {
    let title: String
    let type: String
}

struct WallpaperEngineScanResult: Sendable {
    let videos: [WallpaperEngineVideoCandidate]
    let skippedProjects: [WallpaperEngineSkippedProject]
    let missingFiles: [String]

    var skippedByType: [String: Int] {
        var counts: [String: Int] = [:]
        for item in skippedProjects {
            counts[item.type, default: 0] += 1
        }
        return counts
    }

    var hasAnyProjects: Bool {
        !videos.isEmpty || !skippedProjects.isEmpty || !missingFiles.isEmpty
    }

    var summaryNotice: String? {
        var notes: [String] = []
        if skippedProjects.count == 1, let only = skippedProjects.first, videos.isEmpty {
            if only.type == "scene" {
                notes.append("\"\(only.title)\" is a Wallpaper Engine Scene (scene.pkg / DirectX shaders) and does not contain a video file. Lumen supports Wallpaper Engine Video wallpapers (.mp4/.mov) — to use a Scene on macOS, export or record it as an MP4 first.")
            } else {
                notes.append("\"\(only.title)\" is a Wallpaper Engine \(only.type) item. Lumen natively supports Wallpaper Engine Video wallpapers (.mp4/.mov).")
            }
        } else if !skippedProjects.isEmpty {
            let breakdown = skippedByType
                .sorted { $0.key < $1.key }
                .map { "\($0.value) \($0.key)" }
                .joined(separator: ", ")
            notes.append("Skipped non-video Wallpaper Engine items (\(breakdown)); Lumen natively supports Video wallpapers (.mp4/.mov).")
        }
        if !missingFiles.isEmpty {
            notes.append("\(missingFiles.count) Wallpaper Engine item(s) referenced a missing video file.")
        }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

enum WallpaperEngineImporter {
    static func scan(directory: URL) -> WallpaperEngineScanResult {
        let manager = FileManager.default
        let projectFiles = discoverProjectFiles(in: directory, fileManager: manager)

        var videos: [WallpaperEngineVideoCandidate] = []
        var skippedProjects: [WallpaperEngineSkippedProject] = []
        var missingFiles: [String] = []

        for projectURL in projectFiles {
            let folderURL = projectURL.deletingLastPathComponent()
            guard let data = try? Data(contentsOf: projectURL),
                  let project = try? JSONDecoder().decode(WallpaperEngineProject.self, from: data) else {
                continue
            }

            let rawType = (project.type ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let title = (project.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = title.isEmpty ? folderURL.lastPathComponent : title

            guard rawType == "video" else {
                let bucket = rawType.isEmpty ? "unknown" : rawType
                skippedProjects.append(WallpaperEngineSkippedProject(title: resolvedTitle, type: bucket))
                continue
            }

            guard let relativeFile = project.file?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !relativeFile.isEmpty,
                  let mediaURL = safeResolvedURL(relativePath: relativeFile, inside: folderURL),
                  manager.fileExists(atPath: mediaURL.path) else {
                missingFiles.append(resolvedTitle)
                continue
            }

            videos.append(WallpaperEngineVideoCandidate(
                title: resolvedTitle,
                fileURL: mediaURL,
                folderURL: folderURL,
                tags: (project.tags ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            ))
        }

        return WallpaperEngineScanResult(
            videos: videos,
            skippedProjects: skippedProjects,
            missingFiles: missingFiles
        )
    }

    static func safeResolvedURL(relativePath: String, inside folderURL: URL) -> URL? {
        let normalized = relativePath.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/").map(String.init)
        guard !components.isEmpty, !components.contains(".."), !normalized.hasPrefix("/") else {
            return nil
        }
        let base = folderURL.standardizedFileURL
        let candidate = base.appendingPathComponent(normalized).standardizedFileURL
        guard candidate.path.hasPrefix(base.path + "/") else { return nil }
        return candidate
    }

    private static func discoverProjectFiles(in directory: URL, fileManager: FileManager) -> [URL] {
        let direct = directory.appendingPathComponent("project.json")
        if fileManager.fileExists(atPath: direct.path) {
            return [direct]
        }

        var found: [URL] = []
        if let children = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let nested = child.appendingPathComponent("project.json")
                if fileManager.fileExists(atPath: nested.path) {
                    found.append(nested)
                }
            }
        }
        if !found.isEmpty {
            return found
        }

        // If the user selected a subfolder inside a Wallpaper Engine wallpaper (e.g. shaders/), check its parent.
        let parentProject = directory.deletingLastPathComponent().appendingPathComponent("project.json")
        if parentProject.standardizedFileURL != direct.standardizedFileURL,
           fileManager.fileExists(atPath: parentProject.path) {
            return [parentProject]
        }
        return []
    }
}
