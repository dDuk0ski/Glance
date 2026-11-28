//
//  ScreenCapture.swift
//  Glance
//
//  Screenshots attached to a prompt when the eye toggle is on.
//

import AppKit
import ScreenCaptureKit

enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case noDisplay
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "Glance doesn't have Screen Recording permission."
        case .noDisplay: "Glance couldn't find the display to capture."
        case .encodeFailed: "Glance couldn't encode the screenshot."
        }
    }
}

enum ScreenCapture {
    /// Longest edge sent to the model. Larger images get downscaled by most
    /// providers anyway, and this keeps uploads small.
    static let maxLongEdge: CGFloat = 1568

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system Screen Recording prompt (only the first time it's asked).
    static func requestPermission() {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// A JPEG of the given screen with Glance's own windows left out.
    static func captureJPEG(of screen: NSScreen?) async throws -> Data {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCaptureError.permissionDenied
        }

        let screen = screen ?? NSScreen.main
        let displayID = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplay
        }

        let glance = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: glance, exceptingWindows: [])

        let pixelWidth = filter.contentRect.width * CGFloat(filter.pointPixelScale)
        let pixelHeight = filter.contentRect.height * CGFloat(filter.pointPixelScale)
        let scale = min(1, maxLongEdge / max(pixelWidth, pixelHeight))

        let config = SCStreamConfiguration()
        config.width = Int((pixelWidth * scale).rounded())
        config.height = Int((pixelHeight * scale).rounded())
        config.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw ScreenCaptureError.encodeFailed
        }
        return jpeg
    }

    /// A small copy for the thumbnail next to the prompt.
    static func thumbnail(from jpeg: Data, height: CGFloat = 36) -> NSImage? {
        guard let image = NSImage(data: jpeg), image.size.height > 0 else { return nil }
        let size = NSSize(width: image.size.width * height / image.size.height, height: height)
        let thumbnail = NSImage(size: size)
        thumbnail.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        thumbnail.unlockFocus()
        return thumbnail
    }
}
