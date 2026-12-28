import Darwin
import Foundation

/// Turns the disk index into a short list of explained decisions. The index only
/// finds candidates: each one is measured and checked again on the live disk.
public struct GuidedCleanupAnalyzer: Sendable {
    private struct BuildRule {
        /// Any of these next to the folder proves which tool produced it.
        let markers: [String]
        let extensions: [String]
        let recovery: String
        init(_ markers: [String], extensions: [String] = [], _ recovery: String) {
            self.markers = markers; self.extensions = extensions; self.recovery = recovery
        }
    }

    private static let compile = "Relancez la compilation du projet : elle recrée ce dossier, plus lentement la première fois."
    private static let buildRules: [String: BuildRule] = [
        "build": BuildRule(["CMakeLists.txt", "Makefile", "meson.build", "package.json", "build.gradle", "build.gradle.kts", "settings.gradle",
            "settings.gradle.kts", "pyproject.toml", "setup.py", "pubspec.yaml", "SConstruct"], extensions: ["xcodeproj", "uproject"], compile),
        "dist": BuildRule(["package.json", "pyproject.toml", "setup.py"], compile),
        "out": BuildRule(["CMakeLists.txt", "package.json", "build.gradle"], compile),
        "target": BuildRule(["Cargo.toml", "pom.xml", "build.sbt"], compile),
        ".build": BuildRule(["Package.swift"], compile),
        "cmake-build-debug": BuildRule(["CMakeLists.txt"], compile),
        "cmake-build-release": BuildRule(["CMakeLists.txt"], compile),
        "DerivedData": BuildRule([], extensions: ["xcodeproj", "xcworkspace"], compile),
        "Intermediate": BuildRule([], extensions: ["uproject"], compile),
        "DerivedDataCache": BuildRule([], extensions: ["uproject"], compile),
        ".gradle": BuildRule(["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"], compile),
        ".next": BuildRule(["package.json"], compile),
        "Pods": BuildRule(["Podfile"], "Lancez « pod install » dans le projet. Internet est nécessaire."),
        "node_modules": BuildRule(["package.json"], "Lancez « npm install » (ou l’outil du projet). Internet est nécessaire."),
        ".venv": BuildRule([], "Recréez l’environnement Python du projet et réinstallez ses paquets. Internet est nécessaire."),
        "venv": BuildRule([], "Recréez l’environnement Python du projet et réinstallez ses paquets. Internet est nécessaire.")
    ]
    /// Folders whose large children are separate results, chosen one by one.
    private static let splitNames: Set<String> = ["build", "dist", "out"]
    private static let finishedExtensions: Set<String> = ["dmg", "pkg", "ipa", "apk", "aab", "exe", "msi", "p12", "keystore", "jks", "mobileprovision"]
    private static let installerExtensions: Set<String> = ["dmg", "pkg", "iso", "xip"]
    private static let toolNames: [(fragment: String, name: String)] = [
        ("gnat", "Compilateur Ada (GNAT)"), ("gcc", "Compilateur C/C++ (GCC)"), ("anaconda", "Python (Anaconda)"), ("miniconda", "Python (Miniconda)"),
        ("miniforge", "Python (Miniforge)"), ("texlive", "LaTeX"), ("mysql", "Base de données MySQL"), ("postgres", "Base de données PostgreSQL"),
        ("mongodb", "Base de données MongoDB"), ("hadoop", "Hadoop"), ("spark", "Spark"), ("android", "Outils Android"), ("flutter", "Flutter"),
        ("go", "Langage Go"), ("intel", "Outils Intel"), ("cuda", "Outils NVIDIA")
    ]

    private let environment: GuidedCleanupEnvironment
    public init(environment: GuidedCleanupEnvironment) { self.environment = environment }

    public func analyze(store: DirectoryIndexStore, capacity: Int64, available: Int64) -> AsyncStream<GuidedCleanupEvent> {
        AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            CloudPlaceholders.neverDownload()
            let task = Task.detached(priority: .userInitiated) {
                await RecursiveReadBudget.shared.acquire()
                do {
                    let report = try await run(store: store, capacity: capacity, available: available) { step, fraction in
                        continuation.yield(.progress(.init(step: step, fraction: fraction)))
                    }
                    if !Task.isCancelled { continuation.yield(.completed(report)) }
                } catch is CancellationError {
                } catch { continuation.yield(.failed(error.localizedDescription)) }
                await RecursiveReadBudget.shared.release()
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(store: DirectoryIndexStore, capacity: Int64, available: Int64,
                     progress: @Sendable (String, Double) -> Void) async throws -> GuidedCleanupReport {
        progress("Recherche de vos projets…", 0.02)
        let projects = try await projectFolders(store)
        progress("Répartition du disque…", 0.08)
        let map = try await StorageMapBuilder.build(store: store, home: environment.home, systemRoot: environment.systemRoot,
            projects: projects, capacity: capacity, available: available)
        progress("Programmes en cours d’utilisation…", 0.14)
        let open = environment.openFiles()

        var findings: [GuidedFinding] = []
        let steps: [(String, () async throws -> [GuidedFinding])] = [
            ("Vérification des dossiers de compilation…", { try await projectOutputs(store, open: open) }),
            ("Comparaison des copies de projets…", { try await projectCopies(store, projects: projects, open: open) }),
            ("Installateurs téléchargés…", { installers(open: open) }),
            ("Outils installés à la main…", { manualTools(open: open) + packageArchives(open: open) }),
            ("Docker et simulateurs…", { dockerDisk(open: open) + simulators() }),
            ("Dossiers temporaires…", { temporaryWork(open: open) })
        ]
        for (index, step) in steps.enumerated() {
            try Task.checkCancellation()
            progress(step.0, 0.18 + 0.8 * Double(index) / Double(steps.count))
            findings += try await step.1()
        }
        try Task.checkCancellation()
        findings.sort { $0.size.reclaimableBytes == $1.size.reclaimableBytes ? $0.id < $1.id : $0.size.reclaimableBytes > $1.size.reclaimableBytes }
        progress("Terminé", 1)
        return GuidedCleanupReport(map: map, findings: findings, generatedAt: environment.now)
    }

    // MARK: Projects

    /// Personal working copies only: tools, applications and packages keep their own.
    private func isPersonalWorkFolder(_ path: String) -> Bool {
        let home = environment.home.path
        guard path.hasPrefix(home + "/") else { return false }
        let components = path.dropFirst(home.count + 1).split(separator: "/")
        guard let first = components.first, !first.hasPrefix("."), first != "Library", first != "Applications",
              !StorageMapBuilder.toolFolderNames.contains(String(first)), !DeletionSafetyPolicy.isCloudPath(path),
              !DeletionSafetyPolicy.isManagedGamePath(path) else { return false }
        return !components.dropLast().contains { $0 == "node_modules" || $0 == ".git" || $0.hasSuffix(".app") }
    }

    private func projectFolders(_ store: DirectoryIndexStore) async throws -> [URL] {
        var projects: [URL] = []
        let folders = try await store.directories(named: [".git"]).map { $0.url.deletingLastPathComponent() }
            .filter { isPersonalWorkFolder($0.path) }.sorted { $0.path.count < $1.path.count }
        for folder in folders where !projects.contains(where: { folder.path.hasPrefix($0.path + "/") }) { projects.append(folder) }
        return projects
    }

    private func projectOutputs(_ store: DirectoryIndexStore, open: OpenFileSnapshot) async throws -> [GuidedFinding] {
        let candidates = try await store.directories(named: Array(Self.buildRules.keys), minimumBytes: environment.minimumBytes)
            .filter { isPersonalWorkFolder($0.path) }.sorted { $0.path.count < $1.path.count }
        var accepted: [URL] = [], repositories: [String: GitRepositoryState] = [:], findings: [GuidedFinding] = []
        for candidate in candidates {
            try Task.checkCancellation()
            let folder = candidate.url
            guard let rule = Self.buildRules[folder.lastPathComponent], isRealDirectory(folder),
                  !accepted.contains(where: { folder.path.hasPrefix($0.path + "/") }) else { continue }
            let parent = folder.deletingLastPathComponent()
            var repository: GitRepositoryState?
            if let root = GitRepositoryInspector.workTree(containing: parent, below: environment.home) {
                if repositories[root.path] == nil { repositories[root.path] = GitRepositoryInspector.inspect(root) }
                repository = repositories[root.path]
            }
            // A folder with files saved in Git is source, whatever its name.
            if let repository, repository.isReadable, repository.trackedFileCount(under: folder) > 0 { continue }
            let isPythonEnvironment = folder.lastPathComponent.hasSuffix("venv")
                && FileManager.default.fileExists(atPath: folder.appendingPathComponent("pyvenv.cfg").path)
            guard isPythonEnvironment || hasMarker(rule, in: parent) || repository?.ignores(folder) == true else { continue }
            accepted.append(folder)

            var targets = [folder]
            if Self.splitNames.contains(folder.lastPathComponent) {
                let large = try await store.children(of: folder.path).filter { $0.allocatedSize >= environment.minimumBytes }.map(\.url).filter(isRealDirectory)
                if large.count > 1 { targets = large }
            }
            let project = repository?.workTree ?? parent
            for target in targets {
                let size = ReclaimableMeasure.measure(target, noteworthyExtensions: Self.finishedExtensions)
                guard size.allocatedBytes >= environment.minimumBytes else { continue }
                var checks = useChecks(target, open: open)
                if let repository {
                    checks.append(repository.isReadable ? .init(.reassuring, "Aucun fichier de ce dossier n’est enregistré dans Git : ce n’est pas du code.")
                        : .init(.attention, "Le format Git de ce projet n’est pas reconnu : vérifiez le contenu vous-même."))
                } else {
                    checks.append(.init(.attention, "Ce projet n’est pas suivi par Git : ouvrez le dossier pour vérifier qu’il ne contient rien à garder."))
                }
                if size.noteworthyCount > 0, !["node_modules", ".venv", "venv", "Pods"].contains(folder.lastPathComponent) {
                    checks.append(.init(.attention, "Contient \(size.noteworthyCount) produit(s) fini(s), par exemple \(size.noteworthy[0]) : gardez-les si vous ne les avez pas ailleurs."))
                }
                checks += dateChecks(size)
                findings.append(finding(.projectOutput, target, title: project.lastPathComponent + " · " + relative(target, to: project),
                    summary: "Dossier fabriqué par les outils du projet « \(project.lastPathComponent) ».",
                    consequence: "Le code reste intact. Seuls les résultats de compilation et d’export disparaissent.",
                    recovery: rule.recovery, checks: checks, size: size))
            }
        }
        return findings
    }

    private func projectCopies(_ store: DirectoryIndexStore, projects: [URL], open: OpenFileSnapshot) async throws -> [GuidedFinding] {
        var groups: [String: [(state: GitRepositoryState, bytes: Int64)]] = [:]
        let sizes = try await store.summaries(forPaths: projects.map(\.path))
        for project in projects {
            guard isRealDirectory(project), let state = GitRepositoryInspector.inspect(project), let remote = state.remote else { continue }
            groups[remote, default: []].append((state, sizes[project.path]?.allocatedSize ?? 0))
        }
        var findings: [GuidedFinding] = []
        for copies in groups.values where copies.count > 1 {
            let newest = copies.max { ($0.state.lastActivity ?? .distantPast) < ($1.state.lastActivity ?? .distantPast) }?.state.workTree
            // Small copies free nothing worth a decision, and the copy to keep only helps next to another one.
            let large = copies.filter { $0.bytes >= environment.minimumBytes }
            guard large.contains(where: { $0.state.workTree != newest }) else { continue }
            for copy in large {
                try Task.checkCancellation()
                let folder = copy.state.workTree
                let others = copies.map(\.state.workTree).filter { $0 != folder }.map(displayPath).joined(separator: ", ")
                let size = ReclaimableMeasure.measure(folder)
                var checks = useChecks(folder, open: open) + workChecks(copy.state)
                if folder == newest { checks.insert(.init(.blocking, "C’est la copie utilisée le plus récemment : gardez-la."), at: 0) }
                checks += dateChecks(size)
                findings.append(finding(.projectCopies, folder, title: displayPath(folder),
                    summary: "Copie du projet « \(folder.lastPathComponent) »"
                        + (copy.state.branch.map { ", sur la branche \($0)" } ?? "") + ". Autre(s) copie(s) : \(others).",
                    consequence: "Tout le dossier part, y compris les fichiers jamais enregistrés dans Git : exports, réglages locaux, notes.",
                    recovery: "Le code se retélécharge depuis \(copy.state.remote ?? "son adresse en ligne").", checks: checks, size: size))
            }
        }
        return findings
    }

    /// Work that would exist nowhere else once the folder is gone.
    private func workChecks(_ state: GitRepositoryState) -> [GuidedCheck] {
        guard state.isReadable else { return [.init(.blocking, "Le format Git de ce projet n’est pas reconnu : son travail non envoyé ne peut pas être vérifié.")] }
        var checks: [GuidedCheck] = []
        if state.remote == nil { checks.append(.init(.blocking, "Ce projet n’a aucune adresse en ligne : ce dossier est peut-être le seul exemplaire.")) }
        else if !state.unpublishedBranches.isEmpty {
            checks.append(.init(.blocking, "Travail enregistré mais jamais envoyé en ligne : \(state.unpublishedBranches.prefix(4).joined(separator: ", ")).")) }
        else { checks.append(.init(.reassuring, "Toutes les versions enregistrées ont été envoyées en ligne.")) }
        let changes = state.changes()
        if changes.modified > 0 {
            checks.append(.init(.blocking, "\(changes.modified) fichier(s) modifié(s) sans être enregistré(s), par exemple \(changes.examples.first ?? "")."))
        } else if changes.unverified > 0 {
            checks.append(.init(.blocking, "\(changes.unverified) gros fichier(s) n’ont pas pu être comparés à la version enregistrée."))
        } else { checks.append(.init(.reassuring, "Aucun fichier enregistré dans Git n’a été modifié depuis.")) }
        if state.hasStash { checks.append(.init(.blocking, "Des modifications ont été mises de côté dans Git (« stash »).")) }
        if state.linkedWorkTrees > 0 { checks.append(.init(.blocking, "\(state.linkedWorkTrees) autre(s) dossier(s) de travail dépendent de celui-ci.")) }
        return checks
    }

    // MARK: Downloads

    private func installers(open: OpenFileSnapshot) -> [GuidedFinding] {
        var files: [(url: URL, date: Date?, family: String)] = []
        for name in ["Downloads", "Desktop"] {
            let folder = environment.home.appendingPathComponent(name, isDirectory: true)
            for url in contents(of: folder) where Self.installerExtensions.contains(url.pathExtension.lowercased()) {
                guard let info = metadata(url), info.st_mode & S_IFMT == S_IFREG, Int64(info.st_blocks) * 512 >= min(environment.minimumBytes, 50 * 1_048_576) else { continue }
                files.append((url, Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)), Self.family(of: url)))
            }
        }
        return files.map { file in
            let size = ReclaimableMeasure.measure(file.url)
            var checks = useChecks(file.url, open: open)
            let relatives = files.filter { $0.family == file.family && $0.url != file.url }
            if let newer = relatives.filter({ ($0.date ?? .distantPast) > (file.date ?? .distantPast) }).max(by: { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }) {
                checks.append(.init(.reassuring, "Une version plus récente est aussi présente : \(newer.url.lastPathComponent)."))
            } else if !relatives.isEmpty {
                checks.append(.init(.attention, "C’est la version la plus récente parmi celles présentes."))
            }
            checks += dateChecks(size)
            return finding(.installers, file.url, title: file.url.lastPathComponent,
                summary: "Fichier d’installation, rangé dans « \(file.url.deletingLastPathComponent().lastPathComponent == "Downloads" ? "Téléchargements" : "Bureau") ».",
                consequence: "L’application déjà installée continue de fonctionner.",
                recovery: "Retéléchargez-le depuis son site. Si vous l’avez fabriqué vous-même, vérifiez d’abord qu’il existe ailleurs.",
                checks: checks, size: size)
        }
    }

    /// `Boat-Arena-0.8.3-macOS.dmg` and `Boat-Arena-0.8.6-macOS.dmg` share one family.
    static func family(of url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.lowercased()
            .replacingOccurrences(of: #"\(\d+\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[-_ .]*v?\d+([._]\d+)*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces) + "." + url.pathExtension.lowercased()
    }

    // MARK: Tools

    private func manualTools(open: OpenFileSnapshot) -> [GuidedFinding] {
        let folders = [environment.system("opt"), environment.system("usr/local")]
        let candidates = folders.flatMap(contents).filter { url in
            guard let info = metadata(url) else { return false }
            let isDirectory = info.st_mode & S_IFMT == S_IFDIR
            guard isDirectory || info.st_mode & S_IFMT == S_IFREG else { return false }
            return DeletionSafetyPolicy.allowsGuidedRemoval(url, kind: .manualTools, isDirectory: isDirectory,
                home: environment.home, systemRoot: environment.systemRoot)
        }
        guard !candidates.isEmpty else { return [] }
        let links = commandLinks(), settings = shellSettings()
        return candidates.compactMap { url in
            let size = ReclaimableMeasure.measure(url)
            guard size.allocatedBytes >= environment.minimumBytes, let info = metadata(url) else { return nil }
            let isDirectory = info.st_mode & S_IFMT == S_IFDIR
            let lowered = url.lastPathComponent.lowercased()
            let known = Self.toolNames.first { lowered == $0.fragment || (($0.fragment.count > 2) && lowered.contains($0.fragment)) }?.name
            var checks = useChecks(url, open: open)
            let commands = links.filter { $0.target == url.path || $0.target.hasPrefix(url.path + "/") }.map(\.name)
            if !commands.isEmpty { checks.append(.init(.attention, "Des commandes du Terminal en dépendent : \(commands.prefix(4).joined(separator: ", ")).")) }
            let mentions = settings.filter { $0.text.contains(url.path) }.map(\.name)
            if !mentions.isEmpty { checks.append(.init(.attention, "Votre Terminal l’utilise encore dans \(mentions.joined(separator: ", ")) : un message d’erreur pourra apparaître à l’ouverture.")) }
            if commands.isEmpty, mentions.isEmpty, isDirectory { checks.append(.init(.reassuring, "Aucune commande ni aucun réglage du Terminal n’y fait référence.")) }
            if lowered.contains("sql") || lowered.contains("mongo") { checks.append(.init(.attention, "Une base de données peut contenir vos propres données : exportez-les d’abord.")) }
            let direct = canMoveDirectly(url, info: info)
            if !direct { checks.append(.init(.attention, "Appartient à l’administrateur : macOS vous demandera votre mot de passe, puis la Corbeille se videra depuis le Finder.")) }
            checks += dateChecks(size)
            return finding(.manualTools, url, title: known ?? url.lastPathComponent,
                summary: isDirectory ? "Outil installé dans \(displayPath(url)), en dehors du dossier Applications."
                    : "Archive d’installation laissée dans \(displayPath(url)).",
                consequence: isDirectory ? "Les programmes que vous avez écrits restent, mais vous ne pourrez plus les compiler avec cet outil."
                    : "Rien ne change pour l’outil déjà installé.",
                recovery: "Réinstallez-le depuis son site officiel.", checks: checks, size: size, removal: direct ? .trash : .finder)
        }
    }

    private func packageArchives(open: OpenFileSnapshot) -> [GuidedFinding] {
        let parents = [environment.home, environment.home.appendingPathComponent("opt"), environment.system("opt")]
        let environments = parents.flatMap { parent in ["anaconda3", "miniconda3", "miniforge3", "mambaforge"].map { parent.appendingPathComponent($0) } }
        return environments.compactMap { folder in
            let packages = folder.appendingPathComponent("pkgs", isDirectory: true)
            guard isRealDirectory(packages), let info = metadata(packages),
                  DeletionSafetyPolicy.allowsGuidedRemoval(packages, kind: .packageArchives, isDirectory: true, home: environment.home, systemRoot: environment.systemRoot) else { return nil }
            let size = ReclaimableMeasure.measure(packages)
            guard size.reclaimableBytes >= environment.minimumBytes else { return nil }
            var checks = useChecks(packages, open: open)
            if size.sharedBytes > 0 {
                checks.append(.init(.reassuring, "\(bytes(size.sharedBytes)) de plus sont partagés avec Python installé : ils ne seraient pas libérés et ne sont pas comptés."))
            }
            return finding(.packageArchives, packages, title: folder.lastPathComponent + " · paquets gardés",
                summary: "Archives des paquets Python, conservées après leur installation.",
                consequence: "Python et vos paquets installés continuent de fonctionner.",
                recovery: "Anaconda les retélécharge si besoin.", checks: checks, size: size,
                removal: canMoveDirectly(packages, info: info) ? .trash : .finder)
        }
    }

    private func dockerDisk(open: OpenFileSnapshot) -> [GuidedFinding] {
        let disk = environment.home.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        let size = ReclaimableMeasure.measure(disk)
        guard size.allocatedBytes >= environment.minimumBytes else { return [] }
        let installed = environment.isApplicationInstalled("com.docker.docker")
        var checks = useChecks(disk, open: open)
        checks.append(installed ? .init(.blocking, "Docker est installé : libérez la place depuis ses réglages, pas en supprimant ce fichier.")
            : .init(.attention, "Docker n’est plus installé, mais ce fichier garde vos anciens conteneurs, bases de données et fichiers créés dans Docker."))
        checks += dateChecks(size)
        return [finding(.dockerDisk, disk, title: "Disque virtuel de Docker",
            summary: "Fichier unique qui contient tout ce que Docker a créé.",
            consequence: "Tout ce qui existait seulement dans Docker est perdu une fois la Corbeille vidée.",
            recovery: installed ? "Dans Docker : Réglages, puis Ressources, ou « Clean / Purge data »." : "Impossible à recréer. Pour le lire une dernière fois, réinstallez Docker avant de le supprimer.",
            checks: checks, size: size, removal: installed ? .inspectOnly : .trash)]
    }

    private func simulators() -> [GuidedFinding] {
        let folder = environment.system("Library/Developer/CoreSimulator")
        var size = ReclaimableSize()
        for url in [folder.appendingPathComponent("Images"), folder.appendingPathComponent("Cryptex"),
                    environment.system("System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime")] where isRealDirectory(url) {
            let part = ReclaimableMeasure.measure(url)
            size.allocatedBytes += part.allocatedBytes; size.reclaimableBytes += part.reclaimableBytes; size.fileCount += part.fileCount
            size.latestModification = [size.latestModification, part.latestModification].compactMap { $0 }.max()
            size.isComplete = size.isComplete && part.isComplete
        }
        guard size.allocatedBytes >= environment.minimumBytes else { return [] }
        let installed = environment.isApplicationInstalled("com.apple.dt.Xcode")
        let tool = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl"
        let checks = [installed ? GuidedCheck(.blocking, "Xcode est installé : gérez les simulateurs dans Xcode, Réglages, Composants.")
            : GuidedCheck(.reassuring, "Xcode n’est plus installé : plus rien n’utilise ces simulateurs.")]
        return [finding(.simulators, folder, title: "Systèmes iOS pour simulateurs",
            summary: "Téléchargés par Xcode et protégés par macOS : seul l’outil d’Apple peut les retirer.",
            consequence: "Les simulateurs et les applications de test installées dedans disparaissent, sans passer par la Corbeille.",
            recovery: "Xcode les retélécharge, plusieurs Go par version d’iOS.", checks: checks, size: size,
            removal: installed ? .inspectOnly : .commands(["\(tool) runtime delete all", "\(tool) delete unavailable"]))]
    }

    private func temporaryWork(open: OpenFileSnapshot) -> [GuidedFinding] {
        contents(of: environment.system("private/tmp")).compactMap { folder in
            guard let info = metadata(folder), info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
                  DeletionSafetyPolicy.allowsGuidedRemoval(folder, kind: .temporaryWork, isDirectory: true, home: environment.home, systemRoot: environment.systemRoot) else { return nil }
            let size = ReclaimableMeasure.measure(folder)
            guard size.allocatedBytes >= environment.minimumBytes else { return nil }
            var checks = useChecks(folder, open: open)
            let projects = ([folder] + contents(of: folder)).compactMap { GitRepositoryInspector.inspect($0) }
            for project in projects { checks += workChecks(project) }
            if projects.isEmpty { checks.append(.init(.attention, "Vérifiez que le programme qui l’a créé a terminé son travail.")) }
            if let date = size.latestModification, environment.now.timeIntervalSince(date) < 86_400 {
                checks.append(.init(.blocking, "Modifié depuis moins d’un jour : un travail est peut-être en cours."))
            } else { checks += dateChecks(size) }
            return finding(.temporaryWork, folder, title: folder.lastPathComponent,
                summary: "Dossier de travail créé par un programme dans \(displayPath(folder)).",
                consequence: projects.isEmpty ? "Le programme qui l’a créé devra peut-être recommencer son travail."
                    : "Contient un projet Git : tout ce qui n’a pas été envoyé en ligne serait perdu.",
                recovery: "Le programme concerné le recrée s’il en a besoin.", checks: checks, size: size)
        }
    }

    // MARK: Shared checks

    private func finding(_ kind: GuidedFindingKind, _ url: URL, title: String, summary: String, consequence: String, recovery: String,
                         checks: [GuidedCheck], size: ReclaimableSize, removal: GuidedRemoval = .trash) -> GuidedFinding {
        var checks = checks
        let isDirectory = metadata(url).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false
        if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true || DeletionSafetyPolicy.isCloudPath(url.path) {
            checks.insert(.init(.blocking, "Synchronisé avec iCloud ou un autre service : la suppression toucherait aussi vos autres appareils."), at: 0)
        }
        if removal == .trash || removal == .finder,
           !DeletionSafetyPolicy.allowsGuidedRemoval(url, kind: kind, isDirectory: isDirectory, home: environment.home, systemRoot: environment.systemRoot) {
            checks.insert(.init(.blocking, "Cet emplacement reste protégé par StorageScope."), at: 0)
        }
        if !size.isComplete { checks.append(.init(.attention, "Une partie du contenu n’a pas pu être lue : la taille est un minimum.")) }
        // The reader sees what prevents the removal first.
        let ordered = checks.enumerated().sorted { $0.element.level == $1.element.level ? $0.offset < $1.offset : $0.element.level.rawValue > $1.element.level.rawValue }.map(\.element)
        return GuidedFinding(kind: kind, url: url, isDirectory: isDirectory, title: title, summary: summary, consequence: consequence,
            recovery: recovery, checks: ordered, size: size, removal: removal)
    }

    private func useChecks(_ url: URL, open: OpenFileSnapshot) -> [GuidedCheck] {
        let programs = open.processes(using: url)
        return programs.isEmpty ? [.init(.reassuring, "Aucun programme de votre compte ne l’utilise en ce moment.")]
            : [.init(.blocking, "Utilisé en ce moment par \(programs.prefix(3).joined(separator: ", ")). Quittez-le, puis recalculez.")]
    }

    private func dateChecks(_ size: ReclaimableSize) -> [GuidedCheck] {
        guard let date = size.latestModification else { return [] }
        let days = Int(environment.now.timeIntervalSince(date) / 86_400)
        if days < 2 { return [.init(.attention, "Modifié il y a moins de deux jours.")] }
        return days >= 30 ? [.init(.reassuring, "Rien n’y a changé depuis \(days >= 365 ? "plus d’un an" : "\(days) jours").")] : []
    }

    private func hasMarker(_ rule: BuildRule, in folder: URL) -> Bool {
        if rule.markers.contains(where: { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }) { return true }
        return !rule.extensions.isEmpty && contents(of: folder).contains { rule.extensions.contains($0.pathExtension.lowercased()) }
    }

    /// Commands exposed to the Terminal through symbolic links.
    private func commandLinks() -> [(name: String, target: String)] {
        let folders = [environment.system("usr/local/bin"), environment.system("opt/homebrew/bin"),
                       environment.home.appendingPathComponent("bin"), environment.home.appendingPathComponent(".local/bin")]
        return folders.flatMap(contents).compactMap { url in
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) else { return nil }
            let full = target.hasPrefix("/") ? URL(fileURLWithPath: target) : url.deletingLastPathComponent().appendingPathComponent(target)
            return (url.lastPathComponent, full.standardized.path)
        }
    }

    /// Only used to look for a folder path; nothing read here is shown or kept.
    private func shellSettings() -> [(name: String, text: String)] {
        [".zshrc", ".zprofile", ".zshenv", ".bash_profile", ".bashrc", ".profile"].compactMap { name in
            guard let text = try? String(contentsOf: environment.home.appendingPathComponent(name), encoding: .utf8) else { return nil }
            let active = text.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }.joined(separator: "\n")
            return (name, active)
        }
    }

    private func canMoveDirectly(_ url: URL, info: stat) -> Bool {
        info.st_uid == getuid() && access(url.path, W_OK) == 0 && access(url.deletingLastPathComponent().path, W_OK) == 0
    }

    private func contents(of folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().map { folder.appendingPathComponent($0) }
    }

    private func metadata(_ url: URL) -> stat? {
        var value = stat()
        return lstat(url.path, &value) == 0 ? value : nil
    }

    private func isRealDirectory(_ url: URL) -> Bool { metadata(url).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }

    private func relative(_ url: URL, to parent: URL) -> String {
        url.path.hasPrefix(parent.path + "/") ? String(url.path.dropFirst(parent.path.count + 1)) : url.lastPathComponent
    }

    private func displayPath(_ url: URL) -> String {
        url.path.hasPrefix(environment.home.path + "/") ? "~" + url.path.dropFirst(environment.home.path.count) : url.path
    }

    private func bytes(_ value: Int64) -> String { value.formatted(.byteCount(style: .file).locale(Locale(identifier: "fr_FR"))) }
}
