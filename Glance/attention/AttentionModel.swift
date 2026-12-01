//
//  AttentionModel.swift
//  Glance
//
//  The trained attention classifier and the smoothing that turns its per-frame
//  scores into a dismiss decision. Both are trained and tuned in eval/attention:
//  train.py exports attention_model.json, and AttentionTracker is a line-for-line
//  port of AttentionTracker in smoothing.py.
//

import Foundation

/// Logistic regression over standardized face features (train.py's LogReg).
struct AttentionModel: Decodable {
    let features: [String]
    let mean: [Double]
    let std: [Double]
    let weights: [Double]
    let bias: Double
    let openThreshold: Double
    let closeThreshold: Double
    let windowSeconds: Double
    let dismissAfterSeconds: Double
    /// Standardized values are clipped to ±clipZ so one odd measurement can't dominate.
    let clipZ: Double?
    /// A head pose or eye value this many std from the training mean means the
    /// user isn't facing the notch (or Vision misread the face): score 0.
    let outOfRangeZ: Double?
    let outOfRangeFeatures: [String]?
    /// Score for a frame with no face (the user left or turned away).
    let noFaceScore: Double?

    enum CodingKeys: String, CodingKey {
        case features, mean, std, weights, bias
        case openThreshold = "open_threshold"
        case closeThreshold = "close_threshold"
        case windowSeconds = "window_seconds"
        case dismissAfterSeconds = "dismiss_after_seconds"
        case clipZ = "clip_z"
        case outOfRangeZ = "out_of_range_z"
        case outOfRangeFeatures = "out_of_range_features"
        case noFaceScore = "no_face_score"
    }

    /// The model bundled with the app, or nil if it's missing or malformed.
    static let bundled: AttentionModel? = {
        guard let url = Bundle.main.url(forResource: "attention_model", withExtension: "json") else { return nil }
        return try? load(from: url)
    }()

    static func load(from url: URL) throws -> AttentionModel {
        let model = try JSONDecoder().decode(AttentionModel.self, from: Data(contentsOf: url))
        let n = model.features.count
        guard model.mean.count == n, model.std.count == n, model.weights.count == n else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return model
    }

    /// Probability (0–1) that the user is looking at the notch in this frame.
    func score(_ frame: AttentionFeatures) -> Double {
        if !frame.facePresent, let noFaceScore { return noFaceScore }
        var z = bias
        for (i, name) in features.enumerated() {
            // Missing values become the training mean (z = 0), like train.py.
            guard let raw = value(of: name, in: frame), raw.isFinite else { continue }
            var standardized = (raw - mean[i]) / (std[i] == 0 ? 1 : std[i])
            // Far outside training (e.g. head tilted sideways): the squared terms
            // would explode and read as "looking", so call it looking away.
            if let outOfRangeZ, outOfRangeFeatures?.contains(name) == true, abs(standardized) > outOfRangeZ {
                return 0
            }
            if let clipZ { standardized = min(max(standardized, -clipZ), clipZ) }
            z += weights[i] * standardized
        }
        return 1 / (1 + exp(-z))
    }

    /// A raw column, or a derived "<column>_sq" (the raw value squared, before standardizing).
    private func value(of name: String, in frame: AttentionFeatures) -> Double? {
        if name.hasSuffix("_sq") {
            return frame.value(String(name.dropLast(3))).map { $0 * $0 }
        }
        return frame.value(name)
    }
}

/// Smooths per-frame scores and decides when the user has looked away for long
/// enough to dismiss. Port of smoothing.AttentionTracker:
///   1. smoothed = mean score over the last `window` seconds
///   2. hysteresis: >= open → attending, <= close → looking away, in between → no change
///   3. looking away for `dismissAfter` seconds → dismiss (once, until attending again)
struct AttentionTracker {
    let window: Double
    let openThreshold: Double
    let closeThreshold: Double
    let dismissAfter: Double

    private var buffer: [(t: Double, score: Double)] = []
    private var total = 0.0
    private(set) var attending = true // the reply starts open
    private var awaySince: Double?
    private var dismissed = false

    init(model: AttentionModel) {
        self.init(window: model.windowSeconds, open: model.openThreshold,
                  close: model.closeThreshold, dismissAfter: model.dismissAfterSeconds)
    }

    init(window: Double, open: Double, close: Double, dismissAfter: Double) {
        self.window = window
        self.openThreshold = open
        self.closeThreshold = close
        self.dismissAfter = dismissAfter
    }

    /// Starts a fresh decision when Glance begins acting on the estimate: the reply
    /// counts as just opened, so it closes only after a new look-away. The smoothing
    /// window is kept, so the estimate stays warm.
    mutating func rearm() {
        attending = true
        awaySince = nil
        dismissed = false
    }

    /// Feeds one frame (time in seconds). Returns the smoothed score and whether
    /// this frame is the moment to dismiss.
    mutating func update(time t: Double, score: Double) -> (smoothed: Double, dismiss: Bool) {
        buffer.append((t, score))
        total += score
        while let first = buffer.first, first.t < t - window {
            total -= first.score
            buffer.removeFirst()
        }
        let smoothed = total / Double(buffer.count)

        if smoothed >= openThreshold {
            attending = true
            awaySince = nil
            dismissed = false
        } else if smoothed <= closeThreshold && attending {
            attending = false
            awaySince = t
        }

        var dismiss = false
        if !attending, !dismissed, let awaySince, t - awaySince >= dismissAfter {
            dismissed = true
            dismiss = true
        }
        return (smoothed, dismiss)
    }
}
