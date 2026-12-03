### What's New

- [x] Space Lens: picking a folder or Full Disk while another scan runs parks it in a visible queue instead of stomping the live scan; each waiting folder lists its levels, can be removed individually or cleared with Remove all, and starts breadth-first when the current scan lands, with Level X of Y in the scan banner
- [x] Interaction tests no longer fight the user for focus: views host in offscreen windows, and a tiny cross-process AX driver (compiled once on first run) does the pressing and typing, so the battery runs fully in the background; only the sort-menu test still needs frontmost and is skipped unless PEARCLEANER_TESTS_ALLOW_FRONTMOST=1. CI now compiles and runs the PearcleanerTests bundle on every PR.
- [x] Docker and VM runtimes are now first-class development tools: their entities (images, containers, volumes, networks, build cache, VMs) merge into the same environments list as every other tool, share one sort and the search bar, and appear in the environment menu; zero-size items like docker networks list too
- [x] Docker networks listed with their driver, and only user-defined networks offer removal (bridge/host/none are builtin and never removable)
- [x] Development catalog extended with Ansible, Bun, Colima (own environment, no longer under Docker), GitHub CLI, Jadx, LLVM, Neovim, PowerShell, Terragrunt, Tree-sitter, TypeScript, yt-dlp, plus pip/pipx cache paths
=======
- [x] Space Lens: picking a folder or Full Disk while another scan runs parks it in a visible queue instead of stomping the live scan; each waiting folder lists its levels, can be removed individually or cleared with Remove all, and starts breadth-first when the current scan lands, with Level X of Y in the scan banner
- [x] Standalone test harness (TestsPackages/VMContainerCoverage) drives the VM/container listing code to full llvm-cov coverage with scripted CLI environments, no real runtime installs needed
- [x] VM and container runtimes scan in parallel and stream into the Development list as their own collapsible sections (Docker, Colima, Lima, OrbStack, UTM, minikube), collapsed by default, sharing the path sort options and the search bar; a slow docker daemon delays only its own section, with a loading header and scan row until it lands
- [x] Space Lens: right-click a folder tile to rescan just that subtree. The fresh figure replaces the old one and ancestors rebalance without a full re-measure
- [x] Session elevation: privileged tasks (root scans, snapshots, leftover removal, root thinning, brew uninstall) ask for your password once per session and never install a privileged helper; nothing appears in Login Items and nothing is left behind when Pearcleaner quits
- [x] The old privileged helper daemon is unregistered and removed on first launch of the new version
- [x] Settings shows a Privilege tab describing the session credential, with a Forget button to drop it immediately
- [x] Removed every trace of the old helper: no HelperToolManager, no Session Playground command runner, no pear helper CLI subcommand (now pear privilege), dead helper strings pruned from all translations
- [x] Bundle thinning under /Applications validates every request in-process (location allowlist, symlink and traversal checks) before any elevated write
- [x] Space Lens: disk usage map (treemap and sunburst) for any folder or the whole disk, with breadcrumb drill-down, hover tooltips, and Move to Trash from the map
- [x] Protected system paths (System, Library, Applications, usr, private) render view-only, never deletable from Space Lens
- [x] Rescan with admin authorization when a scan hits unreadable folders; one password covers the whole session
- [x] Partial results stream in while scanning, with cancel; treemap rebalances in place after trashing items
- [x] Scans of TCC-protected folders (root, home, Desktop, Documents, Downloads) without Full Disk Access show a permission wait with Ask Again instead of silently blocking on the OS consent dialog
- [x] Space Lens shows a scanning banner while lazy drill-down or post-trash rescans run, and Cancel stops every running scan
- [x] Treemap tiles nest inside a parent band so containment reads visually; children inherit the parent hue, and .app-style packages stay single atomic tiles at any depth
- [x] Backspace (delete) steps back one level from the focused folder
- [x] Setting for the default Space Lens chart style (Settings > Interface), and the scan runs once and survives page switches; both treemap and sunburst read the same tree
- [x] Development Environments catalog now covers 50+ tools with kind tags (cache, logs, sessions, packages, VM disks, toolchains) and composable rule filters
- [x] Sort path rows in the Development view by name, size, age or folder; sort VM/container rows by size, name or status
- [x] Age sorting for Leftover and Orphaned lists (oldest first)
- [x] Stop action for running docker containers and VMs (colima, lima, OrbStack, minikube, Docker Desktop)
- [x] Orphan confidence score sorting
- [x] App coverage: Docker Desktop, Godot, JetBrains Toolbox, OrbStack, Qt, Rancher Desktop, Sublime Text, Unity, VirtualBox
- [x] AI agent cleanup: Codex, Claude, opencode, jcode, Gemini caches and sessions
- [x] Minimum macOS raised to 14.0; 26.x and 27.x supported
- [x] Ability to hide unused utility pages from global menu in Settings > Interface > Startup View - #476
- [x] "Update All" button now shows progress in toolbar for Updater view
- [x] Add pinyin sorting to homebrew view and updater view - #479
- [x] Warn if updating MAS app with a different source as it can break MAS connection - #484

### Fixes

- [x] Fix pear list-orphaned cli command - #472
- [x] Fix owner of receipt to root:wheel for installd workaround - #475
- [x] Add contentShape around sidebar toggle icons - #485
- [x] Fix computed property not refreshing action buttons in some cases for Updater view
- [x] Reorder some layout components in Updater view
- [x] Translations
