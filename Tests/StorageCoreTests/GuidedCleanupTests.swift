import Darwin
import Foundation
@testable import StorageCore

/// Disposable Mac: a system root with one account inside. Nothing outside is read.
private struct GuidedFixture {
    let root: URL
    var home: URL { root.appendingPathComponent("Users/moi", isDirectory: true) }

    init(_ name: String) throws {
        root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(".StorageScopeGuided-\(name)-\(UUID().uuidString)", isDirectory: true).standardized
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func write(_ path: String, kilobytes: Int = 0, text: String = "x", ageInDays: Double? = nil) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (kilobytes > 0 ? Data(repeating: 97, count: kilobytes * 1_024) : Data(text.utf8)).write(to: url)
        if let ageInDays { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ageInDays * 86_400)], ofItemAtPath: url.path) }
        return url
    }

    func git(_ arguments: String..., in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"] + arguments
        process.currentDirectoryURL = folder
        process.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null", "HOME": root.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        try expect(process.terminationStatus == 0, "git \(arguments.joined(separator: " ")) a échoué dans le dossier d’essai")
    }

    /// A project already sent to a local "online" repository.
    func publishedProject(_ path: String, remote: String = "distant.git") throws -> URL {
        let bare = root.appendingPathComponent(remote)
        if !FileManager.default.fileExists(atPath: bare.path) { try git("init", "--bare", bare.path, in: root) }
        let folder = root.appendingPathComponent(path, isDirectory: true)
        try write(path + "/src/main.c", text: "int main(void) { return 0; }\n")
        try write(path + "/CMakeLists.txt", text: "project(essai)\n")
        try write(path + "/.gitignore", text: "/build/\n*.log\n")
        try git("init", in: folder)
        try git("add", ".", in: folder)
        try git("commit", "-m", "Départ", in: folder)
        try git("remote", "add", "origin", bare.path, in: folder)
        try git("push", "--force", "-u", "origin", "main", in: folder)
        return folder
    }

    private func folderSizes() throws -> [String: Int64] {
        var sizes: [String: Int64] = [root.path: 0]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey])!
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey])
            if values.isDirectory == true { sizes[url.path, default: 0] += 0; continue }
            var parent = url.deletingLastPathComponent()
            while parent.path.hasPrefix(root.path) { sizes[parent.path, default: 0] += Int64(values.totalFileAllocatedSize ?? 0); parent.deleteLastPathComponent() }
        }
        return sizes
    }

    func index() async throws -> DirectoryIndexStore {
        let sizes = try folderSizes()
        let store = try DirectoryIndexStore(volumeID: "guided", root: root, databaseURL: root.appendingPathComponent("index.sqlite"))
        try await store.replaceAll(sizes.map { DirectorySummary(volumeID: "guided", url: URL(fileURLWithPath: $0.key, isDirectory: true), logicalSize: $0.value, allocatedSize: $0.value) })
        return store
    }

    func environment(installed: Set<String> = [], uses: Set<OpenFileSnapshot.Use> = []) -> GuidedCleanupEnvironment {
        GuidedCleanupEnvironment(home: home, systemRoot: root, minimumBytes: 64 * 1_024,
            isApplicationInstalled: { installed.contains($0) }, openFiles: { OpenFileSnapshot(uses: uses) })
    }

    func report(_ environment: GuidedCleanupEnvironment) async throws -> GuidedCleanupReport {
        for await event in GuidedCleanupAnalyzer(environment: environment).analyze(store: try await index(), capacity: 10_000_000, available: 1_000_000) {
            if case .completed(let report) = event { return report }
            if case .failed(let message) = event { throw ValidationError.failed(message) }
        }
        throw ValidationError.failed("L’analyse guidée n’a rendu aucun résultat")
    }
}

func testReclaimableMeasure() throws {
    let fixture = try GuidedFixture("mesure")
    defer { fixture.remove() }
    let shared = try fixture.write("pkgs/partage.bin", kilobytes: 256)
    try fixture.write("pkgs/seul.bin", kilobytes: 128)
    let internalFile = try fixture.write("pkgs/interne.bin", kilobytes: 64)
    try FileManager.default.linkItem(at: internalFile, to: fixture.root.appendingPathComponent("pkgs/interne-bis.bin"))
    try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("env"), withIntermediateDirectories: true)
    try FileManager.default.linkItem(at: shared, to: fixture.root.appendingPathComponent("env/partage.bin"))
    let size = ReclaimableMeasure.measure(fixture.root.appendingPathComponent("pkgs"), noteworthyExtensions: ["bin"])
    try expect(size.allocatedBytes == 448 * 1_024, "Chaque fichier lié ne doit être compté qu’une fois (\(size.allocatedBytes))")
    try expect(size.reclaimableBytes == 192 * 1_024, "Un fichier encore lié ailleurs ne libère rien (\(size.reclaimableBytes))")
    try expect(size.isComplete && size.fileCount == 4 && size.noteworthy.first == "partage.bin", "Le contenu notable doit être cité")
    try expect(!ReclaimableMeasure.measure(fixture.root.appendingPathComponent("absent")).isComplete, "Un dossier absent n’est jamais une mesure complète")
}

func testOpenFileInspector() throws {
    let fixture = try GuidedFixture("ouvert")
    defer { fixture.remove() }
    let folder = fixture.root.appendingPathComponent("travail", isDirectory: true)
    let file = try fixture.write("travail/journal.txt")
    try expect(OpenFileInspector.snapshot().processes(using: folder).isEmpty, "Un dossier inutilisé ne doit pas être signalé")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
    process.arguments = ["-f", file.path]
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    defer { process.terminate() }
    var programs: [String] = []
    for _ in 0..<50 where programs.isEmpty { usleep(40_000); programs = OpenFileInspector.snapshot().processes(using: folder) }
    try expect(programs == ["tail"], "Le programme qui lit un fichier du dossier doit être nommé (\(programs))")
    try expect(OpenFileInspector.snapshot().processes(using: fixture.root.appendingPathComponent("trav")).isEmpty, "Un nom voisin ne doit pas être confondu")
    try expect(OpenFileInspector.isPassingReader("/System/Library/PrivateFrameworks/StorageManagement.framework/Resources/StorageManagementService"), "Une lecture de passage de macOS ne bloque rien")
    for real in ["/usr/libexec/diskimagesiod", "/System/Library/Frameworks/Virtualization.framework/XPCServices/com.apple.Virtualization.VirtualMachine", "/Users/moi/mds"] {
        try expect(!OpenFileInspector.isPassingReader(real), "Un usage réel doit rester signalé : \(real)")
    }
}

func testGitRepositoryInspector() throws {
    let fixture = try GuidedFixture("git")
    defer { fixture.remove() }
    let folder = try fixture.publishedProject("Users/moi/projet")
    func state() throws -> GitRepositoryState {
        guard let state = GitRepositoryInspector.inspect(folder) else { throw ValidationError.failed("Le projet Git doit être reconnu") }
        return state
    }
    let clean = try state()
    try expect(clean.isReadable && clean.branch == "main" && clean.trackedFileCount == 3, "L’index Git doit être lu en entier")
    try expect(clean.unpublishedBranches.isEmpty && !clean.hasStash && clean.changes().modified == 0, "Un projet envoyé et intact ne doit rien signaler")
    try expect(clean.ignores(folder.appendingPathComponent("build")) && !clean.ignores(folder.appendingPathComponent("src")), "Seule une règle nommant le dossier compte")

    try fixture.git("update-index", "--index-version", "4", in: folder)
    try expect(try state().trackedFileCount(under: folder.appendingPathComponent("src")) == 1, "La version 4 de l’index doit être lue")

    let source = folder.appendingPathComponent("src/main.c")
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-500_000)], ofItemAtPath: source.path)
    try expect(try state().changes().modified == 0, "Une date différente sans changement de contenu n’est pas une modification")
    try expect(try state().changes(readingBudget: 0).unverified == 1, "Un fichier non comparé doit être annoncé")
    try Data("int main(void) { return 1; }\n".utf8).write(to: source)
    try expect(try state().changes().examples == ["src/main.c"], "Un contenu modifié de même taille doit être vu")

    try fixture.git("stash", in: folder)
    try expect(try state().hasStash, "Le travail mis de côté doit être vu")
    try fixture.git("checkout", "-b", "essai", in: folder)
    try fixture.write("Users/moi/projet/nouveau.c")
    try fixture.git("add", "nouveau.c", in: folder)
    try fixture.git("commit", "-m", "Jamais envoyé", in: folder)
    try expect(try state().unpublishedBranches == ["essai"], "Une branche jamais envoyée doit être nommée")
    try fixture.git("pack-refs", "--all", in: folder)
    try expect(try state().unpublishedBranches == ["essai"], "Les références regroupées doivent être lues")
    try fixture.git("push", "origin", "essai", in: folder)
    try expect(try state().unpublishedBranches.isEmpty, "Une branche envoyée ne doit plus être signalée")
    try fixture.git("worktree", "add", fixture.root.appendingPathComponent("lié").path, "main", in: folder)
    try expect(try state().linkedWorkTrees == 1, "Un dossier de travail dépendant doit être compté")
    try expect(GitRepositoryInspector.inspect(fixture.root.appendingPathComponent("lié"))?.trackedFileCount == 3, "Un dossier de travail lié doit être lisible")
}

func testGitReaderBoundaries() throws {
    try expect(GitRepositoryInspector.displayRemote("https://moi:jeton-secret@github.com/Moi/Projet.git") == "github.com/moi/projet", "Un jeton ne doit jamais apparaître")
    try expect(GitRepositoryInspector.displayRemote("git@github.com:Moi/Projet.git") == GitRepositoryInspector.displayRemote("https://github.com/Moi/Projet"), "Les deux écritures désignent le même projet")
    for bytes in [Data(), Data("DIRC".utf8), Data("DIRC\0\0\0\u{2}\0\0\0\u{5}".utf8), Data(repeating: 0xff, count: 400)] {
        try expect(GitRepositoryInspector.parseIndex(bytes, digestLength: 20) == nil, "Un index tronqué doit être refusé")
    }
    let fixture = try GuidedFixture("git-formats")
    defer { fixture.remove() }
    let folder = try fixture.publishedProject("Users/moi/projet")
    try fixture.git("update-index", "--split-index", in: folder)
    try expect(GitRepositoryInspector.inspect(folder)?.isReadable == false, "Un index partagé en deux fichiers doit être déclaré illisible")
}

func testGuidedCleanupFindings() async throws {
    let fixture = try GuidedFixture("analyse")
    defer { fixture.remove() }
    // One project with two large results, one finished product, and source named "dist".
    let project = try fixture.publishedProject("Users/moi/Jeux/jeu")
    try fixture.write("Users/moi/Jeux/jeu/build/classes/a.o", kilobytes: 200, ageInDays: 60)
    try fixture.write("Users/moi/Jeux/jeu/build/export/Jeu.dmg", kilobytes: 300, ageInDays: 60)
    try fixture.write("Users/moi/Jeux/jeu/tools/package.json")
    try fixture.write("Users/moi/Jeux/jeu/tools/dist/garde.js", kilobytes: 100)
    try fixture.git("add", "tools", in: project)
    try fixture.git("commit", "-m", "Outils", in: project)
    // A folder called "build" that no tool explains.
    try fixture.write("Users/moi/Documents/build/roman.txt", kilobytes: 200)
    // Two copies of the same project: an old clean one, and an old one with unsent work.
    let clean = try fixture.publishedProject("Users/moi/Anciens/copie")
    let risky = try fixture.publishedProject("Users/moi/Anciens/copie-modifiee")
    for folder in [clean, risky] {
        try fixture.git("fetch", "origin", in: folder)
        for name in ["logs/HEAD", "index"] {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90 * 86_400)], ofItemAtPath: folder.appendingPathComponent(".git/" + name).path)
        }
    }
    try fixture.write("Users/moi/Anciens/copie/donnees.bin", kilobytes: 150)
    try fixture.write("Users/moi/Anciens/copie-modifiee/src/main.c", text: "perdu")
    // Installers, tools, Docker, simulators and temporary folders.
    try fixture.write("Users/moi/Downloads/Jeu-0.8.3-macOS.dmg", kilobytes: 80, ageInDays: 20)
    try fixture.write("Users/moi/Downloads/Jeu-0.8.6-macOS.dmg", kilobytes: 80, ageInDays: 5)
    try fixture.write("Users/moi/Downloads/photo.jpg", kilobytes: 500)
    try fixture.write("opt/gnat-ce-2021/bin/gnatmake", kilobytes: 300, ageInDays: 400)
    try fixture.write("opt/homebrew/Cellar/x", kilobytes: 300)
    try fixture.write("usr/local/lib/libx.a", kilobytes: 300)
    try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("usr/local/bin"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("usr/local/bin/gnatmake"), withDestinationURL: fixture.root.appendingPathComponent("opt/gnat-ce-2021/bin/gnatmake"))
    try fixture.write("Users/moi/.zshrc", text: "# rien\nexport PATH=\(fixture.root.path)/opt/gnat-ce-2021/bin:$PATH\n")
    try fixture.write("Users/moi/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", kilobytes: 400, ageInDays: 300)
    try fixture.write("Library/Developer/CoreSimulator/Images/ios.dmg", kilobytes: 250)
    try fixture.write("private/tmp/essai-ancien/gros.bin", kilobytes: 220, ageInDays: 12)
    try fixture.write("private/tmp/essai-du-jour/gros.bin", kilobytes: 230)

    let report = try await fixture.report(fixture.environment())
    func finding(_ path: String) throws -> GuidedFinding {
        guard let value = report.findings.first(where: { $0.id == fixture.root.path + "/" + path }) else { throw ValidationError.failed("Élément attendu absent : \(path)") }
        return value
    }
    func says(_ finding: GuidedFinding, _ level: GuidedCheck.Level, _ text: String) -> Bool { finding.checks.contains { $0.level == level && $0.text.contains(text) } }

    let classes = try finding("Users/moi/Jeux/jeu/build/classes")
    try expect(classes.canSelect && classes.removal == .trash && classes.title == "jeu · build/classes", "Un résultat de compilation ignoré par Git doit être proposé")
    try expect(says(try finding("Users/moi/Jeux/jeu/build/export"), .attention, "Jeu.dmg"), "Un produit fini doit être signalé avant suppression")
    let old = try finding("Users/moi/Anciens/copie")
    try expect(old.kind == .projectCopies && old.canSelect, "Une copie ancienne, intacte et envoyée peut être choisie : \(old.checks.map(\.text))")
    try expect(says(try finding("Users/moi/Anciens/copie-modifiee"), .blocking, "src/main.c"), "Une copie au travail non enregistré doit être bloquée")
    let current = try finding("Users/moi/Jeux/jeu")
    try expect(says(current, .blocking, "plus récemment") && says(current, .blocking, "jamais envoyé"), "La copie en cours doit rester protégée")
    try expect(says(try finding("Users/moi/Downloads/Jeu-0.8.3-macOS.dmg"), .reassuring, "0.8.6"), "Un ancien installateur doit citer le plus récent")
    let tool = try finding("opt/gnat-ce-2021")
    try expect(tool.title == "Compilateur Ada (GNAT)" && says(tool, .attention, "gnatmake") && says(tool, .attention, ".zshrc"), "Un ancien outil doit citer ce qui y fait référence")
    let docker = try finding("Users/moi/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
    try expect(docker.canSelect && says(docker, .attention, "bases de données"), "Le disque de Docker sans Docker peut être choisi, avec son avertissement")
    let simulator = try finding("Library/Developer/CoreSimulator")
    if case .commands(let commands) = simulator.removal { try expect(commands.first?.hasSuffix("simctl runtime delete all") == true, "La commande d’Apple doit être fournie") }
    else { throw ValidationError.failed("Les simulateurs ne doivent jamais être déplacés par StorageScope") }
    try expect(!simulator.canSelect, "Les simulateurs ne doivent pas être sélectionnables")
    try expect(try finding("private/tmp/essai-ancien").canSelect, "Un ancien dossier temporaire peut être choisi")
    try expect(try finding("private/tmp/essai-du-jour").isBlocked, "Un dossier temporaire du jour doit être bloqué")

    let paths = report.findings.map(\.id)
    for path in ["Users/moi/Jeux/jeu/tools/dist", "Users/moi/Documents/build", "Users/moi/Downloads/photo.jpg", "opt/homebrew", "usr/local/lib"] {
        try expect(!paths.contains(fixture.root.path + "/" + path), "Ne doit jamais être proposé : \(path)")
    }
    let both = [old, try finding("Users/moi/Jeux/jeu"), classes]
    try expect(GuidedCleanupReport.bytes(of: both) == old.size.reclaimableBytes + current.size.reclaimableBytes, "Un résultat contenu dans un projet choisi ne compte pas deux fois")

    // Same disk, with the programs installed and running.
    let busy = try await fixture.report(fixture.environment(installed: ["com.docker.docker", "com.apple.dt.Xcode"],
        uses: [.init(path: classes.url.appendingPathComponent("a.o").path, process: "Compilateur")]))
    let states = Dictionary(uniqueKeysWithValues: busy.findings.map { ($0.id, $0) })
    try expect(states[classes.id]?.checks.first?.text.contains("Compilateur") == true && states[classes.id]?.canSelect == false, "Un dossier utilisé doit être bloqué et nommer le programme")
    try expect(states[docker.id]?.removal == .inspectOnly && states[simulator.id]?.removal == .inspectOnly, "Docker et Xcode installés gardent leurs données")
}

func testStorageMap() async throws {
    let fixture = try GuidedFixture("carte")
    defer { fixture.remove() }
    let project = try fixture.publishedProject("Users/moi/Documents/projet")
    try fixture.write("Users/moi/Documents/projet/build/a.o", kilobytes: 400)
    try fixture.write("Users/moi/Documents/lettre.pages", kilobytes: 100)
    try fixture.write("System/noyau", kilobytes: 300)
    try fixture.write("usr/local/outil/x", kilobytes: 80)
    try fixture.write("Users/moi/Library/Application Support/App/base", kilobytes: 120)
    try fixture.write("Users/moi/.Trash/vieux", kilobytes: 60)
    try fixture.write("Users/moi/.outil/base", kilobytes: 40)
    try fixture.write("Users/moi/Sauvegardes/photo", kilobytes: 20)
    try fixture.write("private/tmp/essai/rendu", kilobytes: 220)
    let map = try await fixture.report(fixture.environment()).map
    func bytes(_ group: StorageMapGroup) -> Int64 { map.entries.first { $0.group == group }?.bytes ?? 0 }
    try expect(bytes(.system) == 300 * 1_024 && bytes(.tools) == 80 * 1_024, "/usr/local ne doit pas être compté dans macOS")
    try expect(bytes(.personal) == 120 * 1_024 && bytes(.trash) == 60 * 1_024 && bytes(.applicationData) == 160 * 1_024, "Chaque dossier doit avoir un seul groupe")
    try expect(bytes(.temporary) == 220 * 1_024 && map.entries.first { $0.group == .temporary }?.parts.first?.url.lastPathComponent == "essai",
        "Un travail temporaire ne doit pas passer pour un fichier de macOS")
    try expect(map.entries.first { $0.group == .personal }?.parts.contains { $0.url.lastPathComponent == "Sauvegardes" } == true, "Un dossier rangé dans le compte doit être nommé")
    try expect(bytes(.projects) > 400 * 1_024 && map.entries.first { $0.group == .projects }?.parts.first?.url.path == project.path, "Un projet dans Documents doit être compté comme projet")
    try expect(map.entries.reduce(Int64(0)) { $0 + $1.bytes } == map.used, "La somme des groupes doit être égale à l’espace occupé")
    try expect(map.entries.last?.group == .unmeasured, "La part illisible doit être annoncée")
}

func testGuidedRemovalPolicy() throws {
    let home = URL(fileURLWithPath: "/Users/moi")
    func allows(_ path: String, _ kind: GuidedFindingKind, directory: Bool = true) -> Bool {
        DeletionSafetyPolicy.allowsGuidedRemoval(URL(fileURLWithPath: path, isDirectory: directory), kind: kind, isDirectory: directory, home: home)
    }
    try expect(allows("/opt/gnat-ce-2021", .manualTools) && allows("/usr/local/ada.tar.gz", .manualTools, directory: false), "Les outils installés à la main doivent être accessibles")
    for path in ["/opt", "/usr/local", "/opt/homebrew", "/usr/local/bin", "/usr/local/Cellar", "/usr/bin", "/opt/outil/bin", "/System", "/Library/Developer", "/Users/moi/Documents"] {
        try expect(!allows(path, .manualTools), "Emplacement refusé attendu : \(path)")
    }
    try expect(allows("/private/tmp/essai", .temporaryWork), "Un dossier temporaire direct doit être accessible")
    for path in ["/private/tmp", "/private/tmp/a/b", "/private/tmp/.caché", "/private/var/db", "/private/tmp/../etc", "/tmp/essai"] {
        try expect(!allows(path, .temporaryWork), "Emplacement refusé attendu : \(path)")
    }
    try expect(allows("/Users/moi/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", .dockerDisk, directory: false), "Seul le disque exact de Docker est accessible")
    try expect(!allows("/Users/moi/Library/Containers/com.docker.docker", .dockerDisk) && !allows("/Users/moi/Library/Containers/com.apple.mail/Data", .dockerDisk), "Aucun autre conteneur ne doit être accessible")
    for kind in GuidedFindingKind.allCases where kind != .manualTools {
        try expect(!DeletionSafetyPolicy.allowsAdministratorRemoval(URL(fileURLWithPath: "/Users/moi/projet/build"), kind: kind, isDirectory: true), "Aucun mot de passe ne doit être demandé pour \(kind.rawValue)")
    }
    try expect(!allows("/Library/Developer/CoreSimulator", .simulators), "Les simulateurs relèvent de l’outil d’Apple")
    for path in ["/Users/moi/Documents", "/Users/moi/Library/Mail", "/Users/moi/.ssh", "/Users/moi", "/opt/outil", "/Users/moi/Library/Mobile Documents/x"] {
        try expect(!allows(path, .projectOutput) && !allows(path, .projectCopies), "Emplacement refusé attendu : \(path)")
    }
}

func testGuidedRemoval() async throws {
    let fixture = try GuidedFixture("suppression")
    defer { fixture.remove() }
    func finding(_ path: String, removal: GuidedRemoval = .trash, blocked: Bool = false) throws -> GuidedFinding {
        let url = fixture.root.appendingPathComponent(path, isDirectory: true)
        try fixture.write(path + "/a.o", kilobytes: 64)
        return GuidedFinding(kind: .projectOutput, url: url, isDirectory: true, title: path, summary: "", consequence: "", recovery: "",
            checks: blocked ? [.init(.blocking, "utilisé")] : [], size: ReclaimableMeasure.measure(url), removal: removal)
    }
    let normal = try finding("normal"), replaced = try finding("remplace"), used = try finding("utilise"), blocked = try finding("bloque", blocked: true)
    let outside = try finding("opt/outil", removal: .finder)
    let usedPath = used.url.appendingPathComponent("a.o").path
    let remover = GuidedItemRemover(openFiles: { OpenFileSnapshot(uses: [.init(path: usedPath, process: "Éditeur")]) })
    let plan = await remover.plan([normal, replaced, used, blocked, outside])
    try expect(!plan.steps.contains { $0.id == blocked.id } && plan.ready.count == 3, "Un élément bloqué ne doit jamais entrer dans le plan")
    // Refused while planning: no request ever reaches Finder from these tests.
    try expect(plan.steps.first { $0.id == outside.id }?.error != nil, "Le Finder ne doit recevoir que les emplacements d’outils autorisés")

    // Another folder takes the reviewed place while the confirmation is open.
    try FileManager.default.moveItem(at: replaced.url, to: fixture.root.appendingPathComponent("remplace-original"))
    try fixture.write("remplace/important.txt")
    let results = Dictionary(uniqueKeysWithValues: await remover.execute(plan).map { ($0.id, $0) })
    if let destination = results[normal.id]?.resultingURL { try? FileManager.default.removeItem(at: destination) }
    try expect(results[normal.id]?.status == .trashed && !FileManager.default.fileExists(atPath: normal.url.path), "L’élément confirmé doit aller dans la Corbeille : \(results[normal.id]?.message ?? "")")
    try expect(results[replaced.id]?.status == .failed && FileManager.default.fileExists(atPath: replaced.url.appendingPathComponent("important.txt").path), "Un dossier remplacé doit rester en place")
    try expect(results[used.id]?.status == .blocked && results[used.id]?.message?.contains("Éditeur") == true && FileManager.default.fileExists(atPath: usedPath), "Un élément devenu utilisé doit rester en place")
    try expect(results[outside.id] == nil && FileManager.default.fileExists(atPath: outside.url.path), "Un élément refusé doit rester en place")
}

func testPathMarkersAndCloudPlaceholders() throws {
    let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)
    func isProtected(_ path: String) -> Bool {
        DeletionSafetyPolicy.isProtectedForUserSelection(URL(fileURLWithPath: path), isDirectory: true, homeURL: home)
    }
    try expect(isProtected("/Users/me/Projets/Été.photoslibrary"), "Une photothèque reste protégée")
    try expect(isProtected("/Users/me/Projets/Vacances.PhotosLibrary/originals/é.heic"), "Son contenu aussi, quelle que soit la casse")
    try expect(!isProtected("/Users/me/Projets/Vacances.photoslibrary-export"), "Un nom ressemblant n’est pas une photothèque")
    try expect(PathMatcher.contains("/a/é/b", anyOf: ["/z/", "/b"]), "Un repère se trouve aussi après une lettre accentuée")
    try expect(!PathMatcher.contains("", anyOf: ["/b"]) && !PathMatcher.contains("/b", anyOf: []), "Rien à chercher ne donne rien")

    try expect(CloudPlaceholders.neverDownload(), "macOS doit accepter de ne rien télécharger pendant une analyse")
    try expect(!CloudPlaceholders.isPlaceholder(FileManager.default.temporaryDirectory), "Un dossier présent sur le disque n’est pas un dossier resté dans le cloud")
    var info = stat()
    info.st_flags = UInt32(SF_DATALESS)
    try expect(CloudPlaceholders.isPlaceholder(info), "Un dossier resté dans le cloud doit être reconnu")
}
