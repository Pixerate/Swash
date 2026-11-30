//
//  AlertTypeSymbol.swift
//  Swash
//
//  The SF Symbol for each GitHub alert (callout) type, shared by the macOS bubble menu and the
//  iOS Insert panel.
//

import PixerateMarkdown

extension AlertType {
    var symbolName: String {
        switch self {
        case .note: return "info.circle"
        case .tip: return "lightbulb"
        case .important: return "exclamationmark.bubble"
        case .warning: return "exclamationmark.triangle"
        case .caution: return "exclamationmark.octagon"
        }
    }
}
