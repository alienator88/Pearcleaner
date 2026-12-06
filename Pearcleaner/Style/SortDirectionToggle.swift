//
//  SortDirectionToggle.swift
//  Pearcleaner
//
//  One-click ascending/descending toggle that sits next to a sort menu.
//

import SwiftUI

/// Borderless small button showing the current direction with its chevron.
/// The localized name doubles as the accessibility label, so screen readers
/// announce the direction instead of a bare icon.
struct SortDirectionToggle: View {
    @Binding var direction: SortDirection

    var body: some View {
        Button {
            direction = direction.toggled
        } label: {
            Label(direction.localizedName, systemImage: direction.systemImage)
                .font(.caption)
        }
        .controlSize(.small)
        .buttonStyle(.borderless)
        .fixedSize()
        .help(String(localized: "Click to reverse the sort order"))
    }
}