import AppKit
import StorageCore
import SwiftUI
import Sparkle

/// Offscreen native rendering, invoked only by the explicit CI validation command.
@MainActor
enum NativeInterfaceValidation {
    static func run() async throws {
        let destination = URL(fileURLWithPath: CommandLine.arguments.last ?? "/tmp/storagescope-ui")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let model = AppModel()
        let sizeFixtureRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".StorageScopeUninstallSize-\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: sizeFixtureRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sizeFixtureRoot) }
        try Data(repeating: 97, count: 131_072).write(to: sizeFixtureRoot.appendingPathComponent("payload"))
        let fixtureApp = InstalledApplication(bundleURL: sizeFixtureRoot, bundleIdentifier: "com.labrioche.size-fixture", displayName: "Size fixture", version: "1", allocatedBytesUpperBound: 0)
        let fixtureCandidate = UninstallCandidate(url: sizeFixtureRoot, group: .applicationBundle, reason: "Disposable size validation", allocatedBytesUpperBound: 0, isDirectory: true, isPackage: true, expectedIdentity: nil, isRemovable: true, isSelectedByDefault: true)
        let sizeModel = AppModel()
        let sizePlan = UninstallPlan(application: fixtureApp, candidates: [fixtureCandidate], isRunning: false)
        sizeModel.uninstallPlan = sizePlan
        sizeModel.isScanning = true
        sizeModel.performUninstall(allowFinderAuthorization: true)
        precondition(!sizeModel.uninstallActionMessage.isEmpty && !sizeModel.uninstallIsWorking,
            "A busy continuation must explain its block instead of silently doing nothing")
        sizeModel.isScanning = false
        precondition(sizeModel.uninstallSelectionSummary(sizePlan).contains("indisponible"))
        await sizeModel.measureUninstallPlan()
        precondition(sizeModel.uninstallSizes[sizeFixtureRoot.path]?.state == .measured && (sizeModel.uninstallSizes[sizeFixtureRoot.path]?.bytes ?? 0) > 0, "Confirmation must measure the bundle, not its directory metadata")
        precondition(sizeModel.uninstallSelectionSummary(sizePlan).contains("Taille mesurée"))
        let updates = SoftwareUpdates()
        let probe = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: updates, delegate: updates)
        updates.updater(probe, didAbortWithError: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue)))
        precondition(updates.status == "Aucune mise à jour compatible disponible.")
        updates.updater(probe, didAbortWithError: NSError(domain: SUSparkleErrorDomain, code: 1002, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)]))
        precondition(updates.status.contains("Connexion indisponible"))
        updates.updater(probe, didAbortWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse))
        precondition(updates.status.contains("Vérification impossible") && updates.symbol != "checkmark.circle")
        let previousOffer = UserDefaults.standard.object(forKey: "lastUpdateOffer")
        let previousOfferDate = UserDefaults.standard.object(forKey: "lastUpdateOfferDate")
        defer { UserDefaults.standard.set(previousOffer, forKey: "lastUpdateOffer"); UserDefaults.standard.set(previousOfferDate, forKey: "lastUpdateOfferDate") }
        updates.presentOffer(version: "9.9.9")
        precondition(updates.showsOffer && updates.availableVersion == "9.9.9")
        updates.dismissOffer()
        precondition(!updates.showsOffer && updates.availableVersion == "9.9.9", "Later hides the banner but preserves the labeled update action")
        updates.presentOffer(version: "9.9.10")
        precondition(updates.showsOffer, "A newer offer must be visible again")
        updates.activityChanged(true)
        precondition(!updates.canInstallOffer && updates.offerDetail.contains("après l’analyse"))
        updates.activityChanged(false)
        updates.updater(probe, didAbortWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        precondition(updates.showsOffer && updates.offerDetail.contains("dernière vérification"))
        precondition(model.sidebar == .applications && SidebarSection.allCases.first == .applications)
        for asset in ["classic-library", "classic-menu", "new-library", "new-game"] {
            precondition(EpicGuideResources.bundle.url(forResource: asset, withExtension: "png", subdirectory: "EpicGuide") != nil, "Offline Epic guide asset missing")
        }
        let storageModel = AppModel()
        let fixture = StorageVolume(id: "fixture", url: URL(fileURLWithPath: "/Volumes/Fixture"), name: "Disque de démonstration", capacity: 0, available: 0, isLocal: true, isInternal: false, statisticsAvailable: false)
        storageModel.volumes = [fixture]; storageModel.selectedVolumeID = fixture.id; storageModel.sidebar = .explorer
        storageModel.explorerDisplayMode = .bubbles; storageModel.searchText = "masqué"
        storageModel.openExplorerStorage(id: fixture.id)
        precondition(storageModel.currentDirectory == fixture.url && storageModel.searchText.isEmpty && storageModel.explorerDisplayMode == .bubbles)
        storageModel.showExplorerStorages(); precondition(storageModel.choosingExplorerStorage)
        let source = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let first = model.iconCache.image(for: source)
        precondition(first === model.iconCache.image(for: source), "Session logo cache must reuse decoded images")
        model.searchText = "Applications"; model.sidebar = .explorer
        precondition(model.searchText.isEmpty)
        model.searchText = "Dossiers"; model.sidebar = .applications
        precondition(model.searchText == "Applications")
        model.sidebar = .explorer; precondition(model.searchText == "Dossiers"); model.resetSectionFilters()
        model.showDirectFiles()
        precondition(model.explorerDisplayMode == .bubbles && !model.explorerShowsGraph)
        model.loadExplorerDirectory(URL(fileURLWithPath: "/Volumes/Test/Child"))
        precondition(model.explorerShowsGraph && model.kindFilter == .all)
        model.explorerDisplayMode = .list
        model.loadExplorerDirectory(URL(fileURLWithPath: "/Volumes/Test/Child"))
        precondition(!model.explorerShowsGraph && model.explorerDisplayMode == .list)
        // The folder requests above exercise navigation. Only the fixture below should feed the screenshots.
        model.cancelExplorerLoading()
        model.explorerDisplayMode = .bubbles
        let weights: [Int64] = [40, 25, 15, 10, 5]
        model.explorerItems = weights.enumerated().map { index, bytes in
            FileSystemItem(url: URL(fileURLWithPath: "/Volumes/Test/Item-\(index)"), name: ["Applications", "Documents", "Jeux", "Vidéo.mp4", "Archives.zip"][index], logicalSize: bytes * 1_073_741_824, allocatedSize: bytes * 1_073_741_824, isDirectory: index < 3, category: index == 3 ? .video : index == 4 ? .archive : .other, sizeIsKnown: true)
        }
        model.bubbleFrame = try ExplorerBubbleLayout.frame(path: "/Volumes/Test", items: model.explorerItems, total: 95 * 1_073_741_824, partial: false)
        precondition(model.bubbleFrame?.folders.count == 5 && model.bubbleFrame?.folders.allSatisfy { $0.depth == 0 } == true)
        model.bubbleMessage = "Tailles mesurées · Dossiers et fichiers de ce niveau"
        model.currentDirectory = URL(fileURLWithPath: "/Volumes/Test")
        for (width, height, suffix) in [(1120.0, 800.0, "large"), (740.0, 560.0, "small")] {
        model.bubbleFrame = try ExplorerBubbleLayout.frame(path: "/Volumes/Test", items: model.explorerItems, total: 95 * 1_073_741_824, partial: false, availableDiameter: height < 600 ? 180 : 400)
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for scale in [1.0, 2.0] {
                let view = ContentView().environmentObject(model).environmentObject(model.explorer).environmentObject(SoftwareUpdates())
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .frame(width: width, height: height)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: width * scale, height: height * scale, alignment: .topLeading)
                let hosting = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width * scale, height: height * scale), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = hosting
                hosting.frame = NSRect(x: 0, y: 0, width: width * scale, height: height * scale)
                hosting.layoutSubtreeIfNeeded()
                try await waitForRows(model.explorerItems.count, in: hosting)
                guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]), !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: destination.appendingPathComponent("macos-bubbles-\(suffix)-\(dark ? "dark" : "light")-\(Int(scale * 100)).png"))
                window.close()
            }
        }
        }
        let demoGame = ManagedGame(id: "guide-demo", name: "Jeu de démonstration", provider: .epic, installURL: URL(fileURLWithPath: "/tmp/StorageScopeGuideDemo"), manifestURL: URL(fileURLWithPath: "/tmp/StorageScopeGuideDemo.item"), uninstallURL: nil)
        let guide = EpicGuideController(game: demoGame, model: model)
        defer { guide.close() }
        for modern in [false, true] {
            let view = EpicGuideView(guide: guide, modern: modern).environment(\.colorScheme, .dark).frame(width: 740, height: 560).background(Color(nsColor: .windowBackgroundColor))
            let hosting = NSHostingView(rootView: view)
            guide.window?.appearance = NSAppearance(named: .darkAqua)
            guide.window?.setContentSize(NSSize(width: 740, height: 560))
            guide.window?.contentView = hosting
            hosting.frame = NSRect(x: 0, y: 0, width: 740, height: 560); hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: destination.appendingPathComponent("macos-epic-guide-\(modern ? "new" : "classic").png"))
        }
        try await renderWorkspace(to: destination)
        try await renderGuidedCleanup(to: destination)
        precondition(!guide.started && !guide.finished, "Rendering the guide must not launch an uninstaller")
        print("PASS native macOS bubble rendering at 100/200%, light/dark, cached icons, storage roots, guided cleanup and both offline Epic guide presentations")
    }

    /// AppKit defers row creation until the column widths and the scroll view have settled.
    private static func waitForRows(_ count: Int, in view: NSView) async throws {
        @MainActor func table(in parent: NSView) -> NSTableView? {
            if let table = parent as? NSTableView { return table }
            for child in parent.subviews {
                if let result = table(in: child) { return result }
            }
            return nil
        }
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            view.layoutSubtreeIfNeeded()
            if let list = table(in: view), list.numberOfRows == count, list.numberOfColumns >= 2,
               list.rowView(atRow: 0, makeIfNecessary: true) != nil {
                try await Task.sleep(for: .milliseconds(100))
                view.layoutSubtreeIfNeeded()
                return
            }
        }
        throw NSError(domain: "StorageScope.InterfaceValidation", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "The Explorer table did not display its \(count) fixture rows."])
    }

    /// Comparable, deterministic desktop views with no dependency on the runner's storage.
    private static func renderWorkspace(to destination: URL) async throws {
        let model = AppModel()
        let unit: Int64 = 1_000_000_000
        let volume = StorageVolume(id: "example", url: URL(fileURLWithPath: "/Volumes/Exemple"), name: "Disque local",
                                   capacity: 512 * unit, available: 164 * unit, isLocal: true, isInternal: true)
        model.volumes = [volume]; model.selectedVolumeID = volume.id
        model.applicationProtectionFilter = 2; model.sizeFilter = .gb1; model.searchText = "filtre"
        model.resetSectionFilters()
        precondition(model.applicationProtectionFilter == 0 && model.sizeFilter == .all && model.searchText.isEmpty)
        let groups: [(ItemCategory, String, Int64)] = [
            (.video, "Montage final.mov", 90), (.application, "Création.app", 60), (.document, "Catalogue.pdf", 42),
            (.image, "Panorama.tiff", 35), (.archive, "Projets.zip", 24), (.audio, "Session.wav", 16),
            (.development, "Module.swift", 12), (.applicationData, "Bibliothèque.db", 9), (.other, "Export.dat", 5)
        ]
        let summaries = groups.map { category, name, amount -> CategorySummary in
            let bytes = amount * unit
            let file = FileSystemItem(url: volume.url.appendingPathComponent(name), logicalSize: bytes / 4,
                                      allocatedSize: bytes / 4, isDirectory: false, category: category, sizeIsKnown: true)
            return CategorySummary(category: category, logicalBytes: bytes, allocatedBytes: bytes, fileCount: 150,
                                   topContributors: [file])
        }
        let report = CategoryReport(summaries: summaries, isComplete: true)
        model.snapshot = ScanSnapshot(root: volume.url, progress: ScanProgress(filesScanned: 1_350, directoriesScanned: 48, allocatedBytesDiscovered: report.identifiedAllocatedBytes),
            topFiles: summaries.flatMap(\.topContributors), topDirectories: [], directoryContents: [:], issues: [],
            completedAt: Date(), volumeID: volume.id, categoryReport: report)
        let names = ["Création", "Musique", "Plans", "Notes", "Photos", "Calendrier", "Aperçu", "StorageScope"]
        let applications = names.enumerated().map { index, name in
            InstalledApplication(bundleURL: volume.url.appendingPathComponent("Applications/\(name).app"),
                bundleIdentifier: "com.example.app\(index)", displayName: name, version: "1.\(index)",
                allocatedBytesUpperBound: 0)
        }
        model.inventory.applications = applications; model.inventory.applicationsLargest = applications
        let symbols = ["paintpalette", "music.note", "map", "note.text", "photo", "calendar", "doc.text.magnifyingglass"]
        for (index, app) in applications.enumerated() {
            if index < symbols.count {
                let badge = NSImage(systemSymbolName: symbols[index], accessibilityDescription: app.displayName)
                model.inventory.applicationIcons[app.id] = badge?.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 44, weight: .medium)
                        .applying(.init(paletteColors: [NSColor(summaries[index].category.tint)])))
            } else {
                model.inventory.applicationIcons[app.id] = BriocheBrand.image
            }
            model.inventory.sizes[app.id] = InstallationSize(bytes: Int64(8 - index) * unit, state: index == 2 ? .partial : .measured)
        }
        for (section, file) in [(SidebarSection.applications, "apps"), (.overview, "overview"), (.categories, "categories"), (.explorer, "drives")] {
            model.sidebar = section
            if section == .explorer { model.showExplorerStorages() }
            for (width, height, dark) in [(1120.0, 800.0, false), (1120.0, 800.0, true), (740.0, 560.0, false)] {
                let view = ContentView().environmentObject(model).environmentObject(SoftwareUpdates())
                    .environment(\.colorScheme, dark ? .dark : .light)
                let name = "macos-\(file)-\(Int(width))-\(dark ? "dark" : "light").png"
                try await render(view, width: width, height: height, dark: dark, to: destination.appendingPathComponent(name))
                if section == .overview && !dark, let first = model.visibleItems.first {
                    model.selectedIDs = [first.id]
                    precondition(model.selectedItems.count == 1)
                    let selectedName = "macos-file-\(Int(width))-light.png"
                    try await render(view, width: width, height: height, dark: false, to: destination.appendingPathComponent(selectedName))
                    model.selectedIDs = []
                }
            }
        }
    }

    /// Invented folders only: the page is drawn, nothing is read, planned or moved.
    private static func renderGuidedCleanup(to destination: URL) async throws {
        let gigabyte: Int64 = 1_000_000_000
        let home = FileManager.default.homeDirectoryForCurrentUser
        func finding(_ kind: GuidedFindingKind, _ path: String, _ title: String, _ bytes: Int64, _ checks: [GuidedCheck], removal: GuidedRemoval = .trash) -> GuidedFinding {
            var size = ReclaimableSize(); size.allocatedBytes = bytes; size.reclaimableBytes = bytes
            return GuidedFinding(kind: kind, url: path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path), isDirectory: true, title: title,
                summary: "Dossier de démonstration.", consequence: "Le code reste intact. Seuls les résultats de compilation disparaissent.",
                recovery: "Relancez la compilation du projet.", checks: checks, size: size, removal: removal)
        }
        let free = GuidedCheck(.reassuring, "Aucun programme de votre compte ne l’utilise en ce moment.")
        let output = finding(.projectOutput, "Projets/Jeu/build/export", "Jeu · build/export", 5 * gigabyte, [.init(.attention, "Contient 2 produits finis, par exemple Jeu.dmg : gardez-les si vous ne les avez pas ailleurs."), free])
        let tool = finding(.manualTools, "/opt/gnat-ce-2021", "Compilateur Ada (GNAT)", 2 * gigabyte, [.init(.attention, "Appartient à l’administrateur : macOS vous demandera votre mot de passe."), free], removal: .finder)
        let findings = [output, finding(.projectOutput, "Projets/Jeu/build/classes", "Jeu · build/classes", 9 * gigabyte, [.init(.blocking, "Utilisé en ce moment par Terminal. Quittez-le, puis recalculez."), free]), tool,
            finding(.simulators, "/Library/Developer/CoreSimulator", "Systèmes iOS pour simulateurs", 8 * gigabyte, [.init(.reassuring, "Xcode n’est plus installé : plus rien n’utilise ces simulateurs.")], removal: .commands(["simctl runtime delete all"]))]
        let amounts: [(StorageMapGroup, Int64)] = [(.system, 40), (.tools, 35), (.projects, 33), (.applications, 24), (.applicationData, 22), (.personal, 12), (.caches, 6), (.unmeasured, 30)]
        let map = StorageMap(capacity: 245 * gigabyte, available: 43 * gigabyte, entries: amounts.map { group, amount in
            StorageMapEntry(group: group, bytes: amount * gigabyte, parts: group == .unmeasured ? [] : [StorageMapPart(url: home.appendingPathComponent("Exemple"), bytes: amount * gigabyte / 2)])
        })
        let model = AppModel()
        model.sidebar = .cleanup
        model.guided.present(GuidedCleanupReport(map: map, findings: findings, generatedAt: Date()), results: [
            GuidedRemovalResult(finding: tool, status: .cancelled, message: "Vous avez annulé la demande de macOS. Rien n’a été déplacé.")
        ])
        model.guided.setSelected(output, true); model.guided.setSelected(findings[1], true)
        precondition(model.guided.selectedIDs == [output.id], "A folder in use must stay out of the selection")
        for dark in [false, true] {
            let page = ContentView().environmentObject(model).environmentObject(SoftwareUpdates()).environment(\.colorScheme, dark ? .dark : .light)
            try await render(page, width: 1_000, height: 2_050, dark: dark, to: destination.appendingPathComponent("macos-guided-cleanup-\(dark ? "dark" : "light").png"))
        }
        let compact = ContentView().environmentObject(model).environmentObject(SoftwareUpdates()).environment(\.colorScheme, .light)
        try await render(compact, width: 740, height: 560, dark: false, to: destination.appendingPathComponent("macos-guided-cleanup-small.png"))
        let details = VStack { ForEach([output, findings[3]]) { GuidedFindingRow(finding: $0, startsExpanded: true) } }.padding(20)
            .environmentObject(model).environmentObject(model.guided).buttonStyle(SoftButtonStyle()).environment(\.colorScheme, .light)
        try await render(details, width: 760, height: 900, dark: false, to: destination.appendingPathComponent("macos-guided-details.png"))
        let plan = await GuidedItemRemover(openFiles: { OpenFileSnapshot(uses: []) }).plan([output, tool])
        precondition(plan.ready.isEmpty, "Invented folders must never be ready to move")
        let confirmation = GuidedConfirmationView(plan: plan).environmentObject(model.guided).buttonStyle(SoftButtonStyle()).environment(\.colorScheme, .light)
        try await render(confirmation, width: 640, height: 520, dark: false, to: destination.appendingPathComponent("macos-guided-confirmation.png"))
    }

    private static func render(_ content: some View, width: Double, height: Double, dark: Bool, to file: URL) async throws {
        let hosting = NSHostingView(rootView: content.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]), !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: file)
        window.close()
    }
}
