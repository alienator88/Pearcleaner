//
//  VMContainerView.swift
//  Pearcleaner
//
//  Development view sections for VM and container runtimes. Each tool's
//  group renders as a collapsible entry in the environments list, sorted
//  by the shared development sort option. Deleting runs the tool's own
//  CLI (after confirmation), or trashes UTM bundles; file paths reuse
//  the app's FileManagerUndo trash flow.
//

import SwiftUI

/// One runtime's collapsible section in the Development list.
struct VMContainerGroupView: View {
    @Environment(\.colorScheme) var colorScheme
    let group: VMContainerGroup
    let sortOption: DevSortOption
    let isCollapsed: Bool
    let onToggle: () -> Void
    let onItemDeleted: () -> Void

    /// Catalog environments share tool names ("Docker", "OrbStack"), so the
    /// backend tells the two apart inside one list.
    private var sectionTitle: String {
        group.backend.isEmpty || group.backend == group.tool
            ? group.tool
            : "\(group.tool) (\(group.backend))"
    }

    private func sortedItems(_ items: [VMContainerGroup.Item]) -> [VMContainerGroup.Item] {
        items.sorted { left, right in
            switch sortOption {
            case .size:
                if left.sizeBytes != right.sizeBytes { return left.sizeBytes > right.sizeBytes }
                return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
            case .name, .age, .folder:
                // Items carry no dates or folders, so those fall back to name order.
                return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
            }
        }
    }

    var body: some View {
        GroupBox {
            if !isCollapsed {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(VMContainerGroup.Section.allCases) { section in
                        let sectionItems = sortedItems(group.items.filter { $0.kind == section })
                        if !sectionItems.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(section.rawValue)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                ForEach(sectionItems) { item in
                                    VMContainerItemRow(item: item) {
                                        onItemDeleted()
                                    }
                                }
                            }
                        }
                    }

                    if group.items.isEmpty, let note = group.note {
                        Text(note)
                            .font(.caption)
                            .italic()
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    } else if !group.items.isEmpty {
                        Text("Deleting a VM disk or volume is irreversible and removes everything inside it. Cleaning docker from inside a VM does not shrink the VM disk file.")
                            .font(.caption2)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .transition(.opacity)
            }
        }
        .groupBoxStyle(.collapsible(
            icon: group.toolIcon,
            title: sectionTitle,
            count: group.items.count,
            isCollapsed: isCollapsed,
            onToggle: onToggle
        ))
    }
}

private struct VMContainerItemRow: View {
    @Environment(\.colorScheme) var colorScheme
    let item: VMContainerGroup.Item
    let onDeleted: () -> Void
    @State private var confirming = false
    @State private var working = false

    var body: some View {
        HStack(spacing: 10) {
            Text(item.badge)
                .font(.caption2.weight(.medium).monospaced())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                .help(item.kind.rawValue)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                    if item.isRunning {
                        Text("running")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                if let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            if item.sizeBytes > 0 {
                Text(formatBytes(item.sizeBytes))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }
            if let provisioned = item.provisionedBytes, provisioned > item.sizeBytes {
                Text("limit \(formatBytes(provisioned))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }

            if let stopCommand = item.stopCommand, item.isRunning {
                Button("Stop") {
                    runStop(stopCommand)
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .foregroundStyle(.orange)
                .disabled(working)
                .help("Stop \(item.name) through \(item.tool); nothing is deleted")
            }

            if item.hostPath != nil, item.deleteCommand == nil {
                Button("Trash") {
                    trashHostArtifact()
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .foregroundStyle(.red)
                .disabled(item.isRunning)
                .help(item.isRunning ? "Stop the VM before deleting" : "Move the VM disk or bundle to Trash")
            } else if let command = item.deleteCommand {
                Button(item.safety == .cache ? "Clean" : "Delete") {
                    confirming = true
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .foregroundStyle(.red)
                .disabled(item.isRunning)
                .help(deleteHelp)
                .confirmationDialog(
                    item.safety == .cache
                        ? "Remove \(item.name)? It can be re-downloaded later."
                        : "Delete \(item.name)? This is irreversible and everything inside will be lost.",
                    isPresented: $confirming,
                    titleVisibility: .visible
                ) {
                    Button(item.safety == .cache ? "Remove" : "Delete", role: .destructive) {
                        runDelete(command)
                    }
                    Button("Cancel", role: .cancel) { }
                } message: {
                    if item.safety == .destructive {
                        Text("VM disks and volumes hold your data (databases, files inside the VM). This cannot be undone.")
                    }
                }
            }

            if working {
                ProgressView()
                    .scaleEffect(0.6)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var deleteHelp: String {
        switch item.safety {
        case .cache:
            return "Remove \(item.name) through \(item.tool); it can be re-pulled later"
        case .destructive:
            return "Delete \(item.name) through \(item.tool); irreversible"
        }
    }

    private func runStop(_ command: [String]) {
        guard !command.isEmpty else { return }
        working = true
        let itemName = item.name
        let tool = item.tool
        DispatchQueue.global(qos: .userInitiated).async {
            let cli = command[0]
            let args = Array(command.dropFirst())
            // Stopping a VM can take a while to unmount and shut down cleanly.
            let ok = DevEnvProcess.run(cli, args, timeout: 120) != nil
            DispatchQueue.main.async {
                self.working = false
                if ok {
                    GlobalConsoleManager.shared.appendOutput("✓ Stopped \(itemName) via \(tool)\n", source: CurrentPage.development.title)
                    onDeleted()
                } else {
                    GlobalConsoleManager.shared.appendOutput("Failed to stop \(itemName) via \(tool); the CLI exited non-zero or timed out\n", source: CurrentPage.development.title)
                }
            }
        }
    }

    private func runDelete(_ command: [String]) {
        guard !command.isEmpty else { return }
        working = true
        let itemName = item.name
        let tool = item.tool
        DispatchQueue.global(qos: .userInitiated).async {
            let cli = command[0]
            let args = Array(command.dropFirst())
            let ok = DevEnvProcess.run(cli, args, timeout: 60) != nil
            DispatchQueue.main.async {
                self.working = false
                if ok {
                    GlobalConsoleManager.shared.appendOutput("✓ Removed \(itemName) via \(tool)\n", source: CurrentPage.development.title)
                    onDeleted()
                } else {
                    GlobalConsoleManager.shared.appendOutput("Failed to remove \(itemName) via \(tool); the CLI exited non-zero or timed out\n", source: CurrentPage.development.title)
                }
            }
        }
    }

    private func trashHostArtifact() {
        guard let path = item.hostPath else { return }
        let url = URL(fileURLWithPath: path)
        let bundleName = "Development - VM Disk (\(item.name))"
        let result = FileManagerUndo.shared.deleteFiles(at: [url], bundleName: bundleName)
        if result {
            GlobalConsoleManager.shared.appendOutput("✓ Trashed \(path)\n", source: CurrentPage.development.title)
            onDeleted()
        } else {
            GlobalConsoleManager.shared.appendOutput("Failed to trash \(path)\n", source: CurrentPage.development.title)
        }
    }
}