//
//  GlobalConsoleManager.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 11/13/24.
//

import Foundation
import SwiftUI

/// Console state persisted across app launches
struct ConsoleState: Codable {
    var isOpen: Bool
    var height: Double

    static let `default` = ConsoleState(isOpen: false, height: 200)
}

/// Global console manager for streaming operation output across all app pages
/// Provides thread-safe console output with source tagging
class GlobalConsoleManager: ObservableObject {
    static let shared = GlobalConsoleManager()

    /// Console output visible to all views
    @MainActor @Published var consoleOutput: String = ""

    /// Tracks if any operation is currently running
    @MainActor @Published var isOperationRunning: Bool = false

    /// Console visibility state (synchronized across all views)
    @MainActor @Published var showConsole: Bool = false

    /// Console height (synchronized across all views)
    @MainActor @Published var consoleHeight: Double = 200

    /// Bytes of console text tolerated before an append trims the buffer back
    /// to `appendTrimLines`. Counting lines on every append would cost O(n) per
    /// line, so trimming is driven by size and amortizes over many appends.
    private static let appendTrimThreshold = 64 * 1024
    private static let appendTrimLines = 300

    private init() {}

    /// Append text to console output with optional source tag
    /// - Parameters:
    ///   - text: Text to append
    ///   - source: Source identifier (e.g., "Homebrew", "PKG", "Daemon")
    @MainActor
    func appendOutput(_ text: String, source: String? = nil) {
        let taggedText: String
        if let source = source, !source.isEmpty {
            // Only add tag if it's the start of a new line or console is empty
            if consoleOutput.isEmpty || consoleOutput.hasSuffix("\n") {
                taggedText = "[\(source)] \(text)"
            } else {
                taggedText = text
            }
        } else {
            taggedText = text
        }

        consoleOutput += taggedText

        // Long brew sessions append thousands of lines while the console is
        // open; without this the buffer only shrinks when the console is hidden.
        if consoleOutput.utf8.count > Self.appendTrimThreshold {
            trimOutput(toLines: Self.appendTrimLines)
            // A single newline-free chunk can defeat the line trim, so cap the
            // hard size too and keep the tail.
            if consoleOutput.utf8.count > Self.appendTrimThreshold {
                consoleOutput = String(consoleOutput.suffix(Self.appendTrimThreshold / 2))
            }
        }
    }

    /// Clear all console output
    @MainActor
    func clearOutput() {
        consoleOutput = ""
    }

    /// Trim console to specified number of lines to prevent memory bloat
    /// - Parameter maxLines: Maximum number of lines to keep (default 300)
    @MainActor
    func trimOutput(toLines maxLines: Int = 300) {
        let lines = consoleOutput.components(separatedBy: "\n")
        if lines.count > maxLines {
            consoleOutput = lines.suffix(maxLines).joined(separator: "\n")
        }
    }
}
