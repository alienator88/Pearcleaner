// swift-tools-version: 5.10
// Standalone coverage harness for the VM/container runtime listing that
// streams into the Development view. Compiles the production files in
// place (no copies) so llvm-cov reports land on the real sources under
// Pearcleaner/Logic and Shared/. The app target itself is unchanged.
import PackageDescription

let package = Package(
    name: "VMContainerCoverage",
    platforms: [.macOS(.v13)],
    products: [.library(name: "VMContainerCoverage", targets: ["VMContainerCoverage"])],
    targets: [
        .target(
            name: "VMContainerCoverage",
            path: ".",
            exclude: [
                "Pearcleaner/Resources",
                "Pearcleaner/Views",
                "Pearcleaner/Style",
                "Pearcleaner/Logic/Brew",
                "Pearcleaner/Logic/AppsUpdater",
                "Pearcleaner/Logic/FileSearch",
                "Pearcleaner/Logic/SpaceLens",
                "Pearcleaner/Logic/TCC",
                "FinderOpen",
                "TestsPackages",
                "announcements.json",
                "Builds",
                "FUNDING.yml",
                "HelperSecurityTests",
                "LICENSE.md",
                "Pear Resources",
                "Pearcleaner.xcodeproj",
                "PearcleanerSentinel",
                "Pearcleaner/PearcleanerApp.swift",
                "Pearcleaner/Logic/PKG",
                "Pearcleaner/Logic/AppCommands.swift",
                "Pearcleaner/Logic/AppInfoFetch.swift",
                "Pearcleaner/Logic/AppPathsFetch.swift",
                "Pearcleaner/Logic/AppState.swift",
                "Pearcleaner/Logic/CLI.swift",
                "Pearcleaner/Logic/Conditions.swift",
                "Pearcleaner/Logic/DeepLink.swift",
                "Pearcleaner/Logic/FuzzySearch.swift",
                "Pearcleaner/Logic/GlobalConsoleManager.swift",
                "Pearcleaner/Logic/KeychainPasswordManager.swift",
                "Pearcleaner/Logic/Lipo.swift",
                "Pearcleaner/Logic/Locations.swift",
                "Pearcleaner/Logic/Logic.swift",
                "Pearcleaner/Logic/PasswordRequestHandler.swift",
                "Pearcleaner/Logic/PearcleanerPreferencesStore.swift",
                "Pearcleaner/Logic/ReversePathsFetch.swift",
                "Pearcleaner/Logic/SessionPrivilegeManager.swift",
                "Pearcleaner/Logic/SparkleSelfUpdater.swift",
                "Pearcleaner/Logic/UndoHistoryManager.swift",
                "Pearcleaner/Logic/UndoManager.swift",
                "Pearcleaner/Logic/UsageScoreEngine.swift",
                "Pearcleaner/Logic/Utilities.swift",
                "README.md",
                "Screenshots",
                "Scripts",
                "Shared/HelperOperationSerialiser.swift",
                "Shared/AppGroupDefaults.swift",
                "Shared/CodesignCheck.swift",
                "Shared/DestructiveOperationSafety.swift",
                "Shared/PrivilegedBundleThinner.swift"
            ],
            sources: [
                "Pearcleaner/Logic/VMContainerInventory.swift",
                "Pearcleaner/Logic/VMContainerPresentation.swift",
                "Pearcleaner/Logic/DevPathCatalog.swift",
                "Pearcleaner/Logic/DevEnvModels.swift",
                "Pearcleaner/Logic/DevEnvProcess.swift",
                "Pearcleaner/Logic/ProcessEnv.swift",
                "Shared/UserProcessEnvironment.swift"
            ]
        ),
        .testTarget(
            name: "VMContainerCoverageTests",
            dependencies: ["VMContainerCoverage"],
            path: "TestsPackages/VMContainerCoverage/Tests"
        )
    ]
)