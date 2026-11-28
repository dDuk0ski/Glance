//
//  ChatFailure.swift
//  Glance
//
//  Turns a failed request into something the notch can explain: what went
//  wrong, in plain words, and the one action most likely to fix it.
//

import Foundation

struct ChatFailure: Equatable {
    enum Kind: Equatable {
        case missingKey, badKey, noCredits, rateLimited, offline, badModel, server, screenAccess, other
    }

    enum Action {
        case openSettings, addCredits, openScreenSettings, retry
    }

    let kind: Kind
    let detail: String

    init(kind: Kind, detail: String? = nil) {
        self.kind = kind
        self.detail = detail ?? Self.defaultDetail(for: kind)
    }

    init(_ error: Error, model: String) {
        if let error = error as? OpenRouterError {
            switch error {
            case .http(let status, let message):
                switch status {
                case 401, 403:
                    self.init(kind: .badKey)
                case 402:
                    self.init(kind: .noCredits)
                case 429:
                    self.init(kind: .rateLimited)
                case 404:
                    self.init(kind: .badModel, detail: Self.badModelDetail(model))
                case 400 where message.localizedCaseInsensitiveContains("model"):
                    self.init(kind: .badModel, detail: Self.badModelDetail(model))
                case 500...:
                    self.init(kind: .server, detail: "OpenRouter or the model's provider had a problem (\(status)). Try again in a moment.")
                default:
                    self.init(kind: .other, detail: message)
                }
            case .api(let message):
                self.init(kind: .other, detail: message)
            case .badResponse:
                self.init(kind: .server, detail: "OpenRouter sent a response Glance couldn't read.")
            }
        } else if let error = error as? ScreenCaptureError, case .permissionDenied = error {
            self.init(kind: .screenAccess)
        } else if let error = error as? URLError, Self.offlineCodes.contains(error.code) {
            self.init(kind: .offline)
        } else {
            self.init(kind: .other, detail: error.localizedDescription)
        }
    }

    var title: String {
        switch kind {
        case .missingKey: "No API key yet"
        case .badKey: "Key not accepted"
        case .noCredits: "Out of credits"
        case .rateLimited: "Slow down a moment"
        case .offline: "You're offline"
        case .badModel: "Model not found"
        case .server: "Provider hiccup"
        case .screenAccess: "Screen access needed"
        case .other: "Something went wrong"
        }
    }

    var symbol: String {
        switch kind {
        case .missingKey: "key.fill"
        case .badKey: "lock.trianglebadge.exclamationmark.fill"
        case .noCredits: "creditcard.fill"
        case .rateLimited: "hourglass"
        case .offline: "wifi.slash"
        case .badModel: "questionmark.square.dashed"
        case .server: "bolt.horizontal.fill"
        case .screenAccess: "eye.trianglebadge.exclamationmark.fill"
        case .other: "exclamationmark.triangle.fill"
        }
    }

    var action: Action {
        switch kind {
        case .missingKey, .badKey, .badModel: .openSettings
        case .noCredits: .addCredits
        case .screenAccess: .openScreenSettings
        case .rateLimited, .offline, .server, .other: .retry
        }
    }

    var actionTitle: String {
        switch kind {
        case .missingKey: "Add key"
        case .badKey, .badModel: "Settings"
        case .noCredits: "Add credits"
        case .screenAccess: "Open Settings"
        case .rateLimited, .offline, .server, .other: "Retry"
        }
    }

    private static func defaultDetail(for kind: Kind) -> String {
        switch kind {
        case .missingKey: "Paste your OpenRouter key in Settings to start asking."
        case .badKey: "OpenRouter didn't accept your API key. It may be mistyped or revoked."
        case .noCredits: "Your OpenRouter account needs credits to keep answering."
        case .rateLimited: "Too many requests at once. Wait a few seconds, then retry."
        case .offline: "Glance can't reach OpenRouter. Check your connection."
        case .badModel: "That model isn't available on OpenRouter."
        case .server: "OpenRouter or the model's provider had a problem. Try again in a moment."
        case .screenAccess: "Turn on Glance under Screen & System Audio Recording, then retry. macOS may ask you to reopen Glance."
        case .other: "The request failed."
        }
    }

    private static func badModelDetail(_ model: String) -> String {
        "“\(model)” isn't available on OpenRouter. Pick another model in Settings."
    }

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .timedOut, .internationalRoamingOff,
    ]
}
