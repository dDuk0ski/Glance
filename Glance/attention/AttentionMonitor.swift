//
//  AttentionMonitor.swift
//  Glance
//
//  Runs the built-in camera while the notch is open and keeps a running estimate
//  of whether the user is looking at it. Glance only acts on it while a reply is
//  on screen (see GlanceChat.watchAttention): starting the camera when the notch
//  opens means the estimate is already warmed up by then.
//  Frames are measured and thrown away; nothing is stored or sent anywhere.
//

import AVFoundation
import Defaults
import OSLog

let attentionLog = os.Logger(subsystem: "edu.csi4130.Glance", category: "attention")

final class AttentionMonitor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = AttentionMonitor()

    /// Bundled model, or nil (then Glance falls back to a fixed delay).
    let model = AttentionModel.bundled

    // Main actor: who needs the camera.
    private var openNotches = Set<ObjectIdentifier>()
    private var watching = false
    private var onUnavailable: (@MainActor () -> Void)?

    // `queue`: the capture session and the running estimate.
    private let queue = DispatchQueue(label: "edu.csi4130.Glance.attention", qos: .userInitiated)
    private var session: AVCaptureSession?
    private var tracker: AttentionTracker?
    private var onLookAway: (@MainActor () -> Void)?
    private var startTime: Double?
    private var frames = 0

    // MARK: - Notch open / closed (main actor)

    @MainActor
    func notchOpened(_ notch: AnyObject) {
        openNotches.insert(ObjectIdentifier(notch))
        startCameraIfNeeded()
    }

    @MainActor
    func notchClosed(_ notch: AnyObject) {
        openNotches.remove(ObjectIdentifier(notch))
        stopCameraIfUnused()
    }

    // MARK: - Watching a reply (main actor)

    /// Calls `onLookAway` once the user has looked away for the model's dismiss
    /// delay, or `onUnavailable` if the camera or model can't be used.
    /// `fresh`: start a new decision (see AttentionTracker.rearm). Pass false to keep
    /// listening after a look-away that was ignored, so it fires again only after
    /// the user has looked back and away once more.
    @MainActor
    func watch(fresh: Bool = true, onLookAway: @escaping @MainActor () -> Void, onUnavailable: @escaping @MainActor () -> Void) {
        guard model != nil, Self.builtInCamera() != nil else {
            attentionLog.notice("attention unavailable: \(self.model == nil ? "no model" : "no built-in camera", privacy: .public)")
            onUnavailable()
            return
        }
        watching = true
        self.onUnavailable = onUnavailable
        startCameraIfNeeded()
        queue.async {
            if fresh { self.tracker?.rearm() }
            self.onLookAway = onLookAway
            attentionLog.notice("watching for attention (camera already running: \(self.session != nil, privacy: .public))")
        }
    }

    @MainActor
    func unwatch() {
        guard watching else { return }
        watching = false
        onUnavailable = nil
        queue.async { self.onLookAway = nil }
        stopCameraIfUnused()
    }

    // MARK: - Camera

    @MainActor
    private func startCameraIfNeeded() {
        guard Defaults[.attentionKeepsOpen], let model, !openNotches.isEmpty || watching else { return }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            Task { @MainActor in
                guard granted else {
                    attentionLog.notice("camera access denied")
                    self.reportUnavailable()
                    return
                }
                // Still wanted after the permission prompt?
                guard !self.openNotches.isEmpty || self.watching else { return }
                self.queue.async {
                    guard self.session == nil else { return }
                    guard let session = self.makeSession() else {
                        attentionLog.notice("built-in camera unavailable")
                        Task { @MainActor in self.reportUnavailable() }
                        return
                    }
                    self.tracker = AttentionTracker(model: model)
                    self.startTime = nil
                    self.frames = 0
                    self.session = session
                    session.startRunning()
                    attentionLog.notice("camera on")
                }
            }
        }
    }

    @MainActor
    private func stopCameraIfUnused() {
        guard openNotches.isEmpty, !watching else { return }
        queue.async {
            guard let session = self.session else { return }
            session.stopRunning()
            self.session = nil
            self.tracker = nil
            self.onLookAway = nil
            attentionLog.notice("camera off after \(self.frames, privacy: .public) frames")
        }
    }

    @MainActor
    private func reportUnavailable() {
        guard watching, let onUnavailable else { return }
        watching = false
        self.onUnavailable = nil
        onUnavailable()
    }

    /// The MacBook's own camera, never a Continuity Camera iPhone: the model was
    /// trained on frames from the camera above the notch.
    static func builtInCamera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
            .devices.first
    }

    private func makeSession() -> AVCaptureSession? {
        guard let camera = Self.builtInCamera(), let input = try? AVCaptureDeviceInput(device: camera) else { return nil }
        let session = AVCaptureSession()
        session.beginConfiguration()
        // Same resolution as the training recordings.
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .vga640x480
        guard session.canAddInput(input) else { return nil }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { return nil }
        session.addOutput(output)
        // Unmirrored, like the OpenCV recordings.
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        session.commitConfiguration()
        return session
    }

    // MARK: - Frames (on `queue`)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let model, tracker != nil, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let start = startTime ?? time
        startTime = start

        let features = AttentionFeatureExtractor.features(in: pixels)
        let score = model.score(features)
        guard let result = tracker?.update(time: time - start, score: score) else { return }
        frames += 1
        if frames % 10 == 0 {
            let values = features.values.map { $0.map { String(format: "%.3f", $0) } ?? "-" }.joined(separator: ",")
            attentionLog.debug("t=\(time - start, privacy: .public) score=\(score, privacy: .public) smoothed=\(result.smoothed, privacy: .public) features=\(values, privacy: .public)")
        }
        // Decisions only count while a reply is being watched.
        if result.dismiss, let onLookAway {
            attentionLog.notice("looked away at t=\(time - start, privacy: .public)")
            self.onLookAway = nil
            Task { @MainActor in onLookAway() }
        }
    }
}
