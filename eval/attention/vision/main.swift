//
//  vision_features: Apple Vision feature extraction for Glance attention detection.
//
//  The Vision counterpart of features_mp.py. Reads the recordings made by collect.py
//  and writes one feature CSV per session, in the same format:
//
//      raw/<person>_<session>.mp4
//      raw/<person>_<session>_labels.csv   -->   data/vision_<person>_<session>.csv
//
//  The per-frame math is Glance/attention/AttentionFeatures.swift, the same file the
//  app compiles, so the model trains on exactly what the app measures live.
//
//  Build and run from eval/attention (macOS only):
//      ./vision/build.sh
//      ./vision_features                 # every session in raw/ without a CSV yet
//      ./vision_features damjan_1        # just these sessions
//      ./vision_features --force         # redo existing CSVs
//      ./vision_features --include-test  # also TEST_ sessions from collect.py --quick
//

import AVFoundation
import Foundation

let outColumns = [
    "person", "session", "frame", "timestamp", "dot_x", "dot_y", "label", "laptop",
] + AttentionFeatures.columns + ["target"]
let labelColumns = ["person", "session", "frame", "timestamp", "dot_x", "dot_y", "label", "laptop", "target"]

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let rawDir = root.appendingPathComponent("raw")
let dataDir = root.appendingPathComponent("data")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func format(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "" }
    return String(format: "%.6f", value)
}

/// labels.csv rows by frame index. collect.py writes no commas inside fields.
func loadLabels(_ url: URL) -> [Int: [String: String]] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var lines = text.split(whereSeparator: \.isNewline).map(String.init)
    guard !lines.isEmpty else { return [:] }
    let header = lines.removeFirst().split(separator: ",", omittingEmptySubsequences: false).map(String.init)
    var result: [Int: [String: String]] = [:]
    for line in lines {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        var row: [String: String] = [:]
        for (key, value) in zip(header, fields) { row[key] = value }
        if let frame = row["frame"].flatMap(Int.init) { result[frame] = row }
    }
    return result
}

func processSession(_ stem: String, force: Bool) -> Bool {
    let video = rawDir.appendingPathComponent("\(stem).mp4")
    let labelsURL = rawDir.appendingPathComponent("\(stem)_labels.csv")
    let out = dataDir.appendingPathComponent("vision_\(stem).csv")
    let fm = FileManager.default

    guard fm.fileExists(atPath: video.path), fm.fileExists(atPath: labelsURL.path) else {
        print("[\(stem)] missing \(stem).mp4 or \(stem)_labels.csv, skipping")
        return false
    }
    if fm.fileExists(atPath: out.path) && !force {
        print("[\(stem)] \(out.lastPathComponent) exists (use --force to overwrite), skipping")
        return false
    }
    let labels = loadLabels(labelsURL)
    guard let lastNeeded = labels.keys.max() else {
        print("[\(stem)] labels file is empty, skipping")
        return false
    }

    let asset = AVURLAsset(url: video)
    guard let track = asset.tracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else {
        print("[\(stem)] cannot open video, skipping")
        return false
    }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else {
        print("[\(stem)] cannot decode video: \(reader.error?.localizedDescription ?? "unknown error"), skipping")
        return false
    }

    print("[\(stem)] \(labels.count) labelled frames to process...")
    var lines = [outColumns.joined(separator: ",")]
    var rows = 0, faces = 0
    var index = 0
    var seconds = 0.0
    while index <= lastNeeded, let sample = output.copyNextSampleBuffer() {
        defer { index += 1 }
        guard let label = labels[index], let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
        let start = Date()
        let features = AttentionFeatureExtractor.features(in: pixels)
        seconds += Date().timeIntervalSince(start)
        rows += 1
        if features.facePresent { faces += 1 }

        var fields: [String] = labelColumns.prefix(8).map { label[$0] ?? "" }
        fields += features.values.enumerated().map { i, value in
            i == 0 ? (features.facePresent ? "1" : "0") : format(value)
        }
        fields.append(label["target"] ?? "")
        lines.append(fields.joined(separator: ","))
        if index > 0 && index % 1000 == 0 { print("[\(stem)]   \(index) frames read") }
    }
    if rows < labels.count {
        print("[\(stem)] warning: video ended early; got \(rows) of \(labels.count) labelled frames")
    }

    try? fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
    do {
        try (lines.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
    } catch {
        fail("[\(stem)] couldn't write \(out.path): \(error.localizedDescription)")
    }
    let found = rows == 0 ? 0 : Double(faces) / Double(rows) * 100
    let ms = rows == 0 ? 0 : seconds / Double(rows) * 1000
    print(String(format: "[\(stem)] face found in %.1f%% of %d frames, %.1f ms per frame", found, rows, ms))
    print("[\(stem)] wrote data/\(out.lastPathComponent)")
    return true
}

// MARK: - Main

var args = Array(CommandLine.arguments.dropFirst())
let force = args.contains("--force")
let includeTest = args.contains("--include-test")
args.removeAll { $0.hasPrefix("--") }

guard FileManager.default.fileExists(atPath: rawDir.path) else {
    fail("No raw/ folder here. Run this from eval/attention, after recording with collect.py.")
}
var stems = args
if stems.isEmpty {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: rawDir.path)) ?? []
    stems = files.filter { $0.hasSuffix("_labels.csv") }.map { String($0.dropLast("_labels.csv".count)) }.sorted()
    if !includeTest { stems.removeAll { $0.hasPrefix("TEST_") } }
}
if stems.isEmpty { fail("No sessions found in raw/.") }
let written = stems.filter { processSession($0, force: force) }.count
print("Done: \(written) of \(stems.count) session(s) written.")
