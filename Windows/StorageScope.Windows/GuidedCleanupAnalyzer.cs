using System.IO;
using System.Text.RegularExpressions;
using static StorageScope.Windows.GuidedCheckLevel;
using static StorageScope.Windows.GuidedFindingKind;

namespace StorageScope.Windows;

internal static class GuidedCleanupAnalyzer
{
    private const long MiB = 1024 * 1024;
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;
    private static readonly Dictionary<string, string[]> Markers = new(Paths)
    {
        ["build"] = ["CMakeLists.txt", "Makefile", "meson.build", "package.json", "build.gradle", "build.gradle.kts",
            "settings.gradle", "settings.gradle.kts", "pyproject.toml", "setup.py", "pubspec.yaml", "SConstruct", "*.uproject"],
        ["dist"] = ["package.json", "pyproject.toml", "setup.py"],
        ["out"] = ["CMakeLists.txt", "package.json", "build.gradle"],
        ["target"] = ["Cargo.toml", "pom.xml", "build.sbt"],
        ["cmake-build-debug"] = ["CMakeLists.txt"], ["cmake-build-release"] = ["CMakeLists.txt"],
        ["intermediate"] = ["*.uproject"], ["deriveddatacache"] = ["*.uproject"],
        [".gradle"] = ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
        [".next"] = ["package.json"], ["node_modules"] = ["package.json"],
        ["bin"] = ["*.csproj", "*.fsproj", "*.vbproj"], ["obj"] = ["*.csproj", "*.fsproj", "*.vbproj"],
        [".build"] = ["Package.swift"], ["venv"] = [], [".venv"] = []
    };
    private static readonly HashSet<string> Split = new(Paths) { "build", "dist", "out" };
    private static readonly HashSet<string> Environments = new(Paths) { "anaconda3", "miniconda3", "miniforge3", "mambaforge" };
    private static readonly HashSet<string> InstallExtensions = new(Paths) { ".msi", ".msix", ".msixbundle", ".appx", ".appxbundle", ".iso" };
    private static readonly HashSet<string> ToolArchives = new(Paths) { ".zip", ".7z", ".tar", ".gz", ".xz" };

    internal static IReadOnlyList<GuidedFinding> WithoutNested(IEnumerable<GuidedFinding> findings)
    {
        var roots = new HashSet<string>(Paths);
        var kept = new List<GuidedFinding>();
        foreach (var item in findings.DistinctBy(item => item.Path, Paths).OrderBy(item => item.Path.Length))
        {
            var parent = Path.GetDirectoryName(item.Path);
            while (parent is not null && !roots.Contains(parent)) parent = Path.GetDirectoryName(parent);
            if (parent is not null) continue;
            kept.Add(item);
            if (item.IsDirectory) roots.Add(item.Path);
        }
        return kept;
    }

    internal static long Bytes(IEnumerable<GuidedFinding> findings)
    {
        long total = 0;
        foreach (var item in WithoutNested(findings))
            total = item.Size > long.MaxValue - total ? long.MaxValue : total + Math.Max(0, item.Size);
        return total;
    }

    internal static GuidedFinding Recognized(CleanupCandidate candidate, CancellationToken token = default)
    {
        var checks = new List<GuidedCheck>();
        try
        {
            if (candidate.Snapshot is null) throw new IOException("Identité absente. Relancez l’analyse.");
            GuidedFiles.Inspect(candidate.Path, token);
        }
        catch (Exception error) when (GuidedFiles.Unavailable(error)) { checks.Add(new(Blocking, error.Message)); }
        return new(RecognizedItem, candidate, candidate.Name, candidate.Reason, candidate.Consequence,
            "Restaurez cet élément depuis la Corbeille avant de la vider.", checks);
    }

    internal static void Revalidate(GuidedFinding finding, CancellationToken token, FileSnapshot? verifiedIdentity = null)
    {
        token.ThrowIfCancellationRequested();
        if (!finding.CanSelect || finding.Candidate.Snapshot is not { } expected)
            throw new IOException("Cet élément reste protégé. Relancez l’analyse.");
        try
        {
            var path = finding.Path;
            GuidedFiles.RequireLocal(path);
            if (finding.Kind != RecognizedItem && !DeletionSafetyPolicy.IsWithin(path, finding.Profile))
                throw new IOException("Dossier en dehors du profil analysé.");
            if (finding.Kind == ProjectOutput)
            {
                if (finding.OutputRoot is not { } output || !DeletionSafetyPolicy.IsWithin(path, output) || !HasMarker(output))
                    throw new IOException("Le projet d’origine a changé. Relancez l’analyse.");
                var project = GuidedGit.WorkTree(Path.GetDirectoryName(output)!, finding.Profile);
                if (project is not null && GuidedGit.Tracks(project, output, token))
                    throw new IOException("Ce dossier contient maintenant des fichiers suivis par Git.");
            }
            if (finding.Kind == PackageArchives && !HasCondaMarker(Path.GetDirectoryName(path)!))
                throw new IOException("L’environnement Conda a changé.");
            // Prepare and ExecuteAsync already checked the complete tree immediately
            // before this call. Standalone callers must perform that check here.
            if (verifiedIdentity is null) DeletionSafetyPolicy.Revalidate(path, expected, token, finding.Candidate.GameCache);
            else if (verifiedIdentity != expected) throw new IOException("L’élément a changé depuis l’analyse.");
            var measured = GuidedFiles.Inspect(path, token);
            if (finding.Kind == TemporaryWork && measured.Latest > DateTime.UtcNow.AddDays(-1))
                throw new IOException("Le dossier temporaire a servi depuis moins d’un jour.");
        }
        catch (Exception error) when (GuidedFiles.Unavailable(error) && error is not IOException)
        { throw new IOException("Vérification impossible. " + error.Message, error); }
    }

    internal static IReadOnlyList<GuidedFinding> Analyze(ScanResult scan, CancellationToken token,
        IProgress<(string Step, double Fraction)>? progress = null, string? home = null, long minimumBytes = 200 * MiB)
    {
        token.ThrowIfCancellationRequested();
        var profile = Path.TrimEndingDirectorySeparator(Path.GetFullPath(home ?? DeletionSafetyPolicy.Home));
        if (!DeletionSafetyPolicy.IsWithin(profile, scan.Root) && !DeletionSafetyPolicy.IsWithin(scan.Root, profile)) return [];
        var findings = new List<GuidedFinding>();
        var projects = new List<GuidedGit.Project>();
        var folders = new Dictionary<string, long>(Paths);
        var local = Path.Combine(profile, "AppData", "Local");
        var temp = Path.Combine(local, "Temp");
        bool InScope(string path) => DeletionSafetyPolicy.IsWithin(path, scan.Root) && DeletionSafetyPolicy.IsWithin(path, profile);
        long Estimate(string path) => scan.DirectorySizes.GetValueOrDefault(path);

        void Add(GuidedFindingKind kind, string path, long estimate, bool directory, string title,
            string summary, string consequence, string recovery, List<GuidedCheck> checks, string? outputRoot = null)
        {
            token.ThrowIfCancellationRequested();
            var threshold = kind switch
            {
                Installers => Math.Min(minimumBytes, 50 * MiB),
                PackageArchives => 1L, // The size threshold applies to the whole set of loose archives.
                _ => minimumBytes
            };
            if (estimate < threshold || !InScope(path)) return;
            FileSnapshot? snapshot = null;
            var bytes = estimate;
            if (!checks.Any(check => check.Level == Blocking))
            {
                try
                {
                    GuidedFiles.RequireLocal(path);
                    if (DeletionSafetyPolicy.BlockReason(path) is { } reason) throw new IOException(reason);
                    var measure = GuidedFiles.Inspect(path, token);
                    bytes = measure.Bytes;
                    if (bytes < threshold) return;
                    var age = (DateTime.UtcNow - measure.Latest).TotalDays;
                    if (kind == TemporaryWork && age < 1)
                        checks.Add(new(Blocking, "Modifié depuis moins d’un jour. Un travail est peut-être en cours."));
                    else if (age < 2) checks.Add(new(Attention, "Modifié il y a moins de deux jours."));
                    else if (age >= 30) checks.Add(new(Reassuring, $"Aucune modification depuis {(int)age} jours."));
                    if (kind == ProjectOutput && measure.Export is not null && !Paths.Equals(Path.GetFileName(outputRoot), "node_modules"))
                        checks.Add(new(Attention, $"L’export « {measure.Export} » est peut-être à conserver."));
                    if (!checks.Any(check => check.Level == Blocking))
                    {
                        snapshot = DeletionSafetyPolicy.Capture(path, token);
                        if (snapshot.IsDirectory != directory) throw new IOException("Le type de l’élément a changé.");
                        checks.Add(new(Reassuring, "Aucun fichier verrouillé détecté lors du contrôle."));
                    }
                }
                catch (Exception error) when (GuidedFiles.Unavailable(error))
                {
                    snapshot = null;
                    checks.Add(new(Blocking, error.Message));
                }
            }
            var candidate = new CleanupCandidate(path, summary, bytes, directory, GuidedFinding.GroupName(kind), consequence, Snapshot: snapshot);
            findings.Add(new GuidedFinding(kind, candidate, title, summary, consequence, recovery,
                checks.OrderByDescending(check => check.Level).ToArray()) { OutputRoot = outputRoot, Profile = profile });
        }

        progress?.Report(("Recherche des projets…", 0.02));
        foreach (var (path, size) in scan.DirectorySizes)
        {
            token.ThrowIfCancellationRequested();
            if (size < minimumBytes && !Paths.Equals(Path.GetFileName(path), ".git")) continue;
            if (!InScope(path) || Paths.Equals(path, profile)) continue;
            if (size >= minimumBytes) folders[path] = size;
            if (Paths.Equals(Path.GetFileName(path), ".git") && Path.GetDirectoryName(path) is { } parent &&
                Personal(parent, profile) && GuidedGit.Describe(parent) is { } project) projects.Add(project);
        }

        progress?.Report(("Vérification des dossiers de compilation…", 0.15));
        var accepted = new List<string>();
        var children = folders.Keys.ToLookup(path => Path.GetDirectoryName(path)!, Paths);
        foreach (var (path, size) in folders.OrderBy(pair => pair.Key.Length))
        {
            token.ThrowIfCancellationRequested();
            var name = Path.GetFileName(path);
            if (!Markers.ContainsKey(name) || !Personal(path, profile) || accepted.Any(root => DeletionSafetyPolicy.IsWithin(path, root))) continue;
            var parent = Path.GetDirectoryName(path)!;
            var checks = new List<GuidedCheck>();
            string? repository = null;
            try
            {
                if (!HasMarker(path)) continue;
                repository = GuidedGit.WorkTree(parent, profile);
                if (repository is null)
                    checks.Add(new(Attention, "Ce projet n’est pas suivi par Git. Vérifiez le contenu avant de le déplacer."));
                else
                {
                    if (GuidedGit.Tracks(repository, path, token)) continue;
                    checks.Add(new(Reassuring, "Aucun fichier de ce dossier n’est suivi dans l’index Git."));
                }
            }
            catch (Exception error) when (GuidedFiles.Unavailable(error)) { checks.Add(new(Blocking, error.Message)); }
            accepted.Add(path);
            var project = repository ?? parent;
            var parts = Split.Contains(name) ? children[path].ToArray() : [];
            var recovery = name.ToLowerInvariant() switch
            {
                "node_modules" => "Réinstallez les dépendances avec le gestionnaire de paquets du projet, par exemple npm install.",
                ".venv" or "venv" => "Recréez l’environnement Python et réinstallez ses paquets.",
                _ => "Relancez la compilation du projet. Elle prendra plus de temps la première fois."
            };
            foreach (var target in parts.Length > 1 ? parts : [path])
                Add(ProjectOutput, target, Paths.Equals(target, path) ? size : folders[target], true,
                    Path.GetFileName(project) + " · " + Path.GetRelativePath(project, target),
                    $"Dossier produit par les outils du projet « {Path.GetFileName(project)} ».",
                    "Les fichiers générés, les exports et toute modification manuelle de ce dossier disparaîtront.",
                    recovery, [.. checks], path);
        }

        progress?.Report(("Comparaison des copies de projets…", 0.45));
        foreach (var group in projects.GroupBy(project => project.Remote).Where(group => group.Count() > 1))
        {
            var copies = group.OrderByDescending(project => project.Activity).ThenBy(project => project.Path, Paths).ToList();
            foreach (var copy in copies.Where(project => Estimate(project.Path) >= minimumBytes))
            {
                token.ThrowIfCancellationRequested();
                var checks = GuidedGit.Checks(copy.Path, token).ToList();
                checks.Add(new(Blocking, copy == copies[0] ? "C’est la copie utilisée le plus récemment. Gardez-la."
                    : "La synchronisation des fichiers locaux n’est pas garantie. Les dossiers Git restent protégés."));
                var other = copies.First(project => project != copy);
                Add(ProjectCopies, copy.Path, Estimate(copy.Path), true, Path.GetFileName(copy.Path),
                    $"Même origine Git que {other.Path}.", "Une copie peut contenir des modifications locales et des fichiers non suivis.",
                    "Vérifiez les branches, les modifications et les fichiers non suivis dans votre client Git.", checks);
            }
        }

        progress?.Report(("Installateurs et outils téléchargés…", 0.62));
        var installers = new List<FileInfo>();
        foreach (var folder in new[] { "Downloads", "Desktop" }.Select(name => Path.Combine(profile, name)).Where(InScope))
            installers.AddRange(Files(folder, token).Where(file => IsInstaller(file.Name) && file.Length >= Math.Min(minimumBytes, 50 * MiB)));
        foreach (var group in installers.GroupBy(file => Family(file.Name), Paths))
        {
            var latest = group.MaxBy(file => file.LastWriteTimeUtc)!;
            foreach (var file in group)
            {
                var checks = new List<GuidedCheck>();
                if (file.LastWriteTimeUtc < latest.LastWriteTimeUtc) checks.Add(new(Reassuring, $"Le fichier « {latest.Name} » est plus récent."));
                else if (group.Count() > 1) checks.Add(new(Attention, "C’est le fichier le plus récent de cette série."));
                Add(Installers, file.FullName, file.Length, false, file.Name, "Fichier d’installation du Bureau ou de Téléchargements.",
                    "L’application déjà installée reste disponible. Conservez les images disque et programmes portables encore utiles.",
                    "Téléchargez-le de nouveau depuis son site officiel ou restaurez-le depuis la Corbeille.", checks);
            }
        }

        foreach (var parent in new[] { Path.Combine(profile, "tools"), Path.Combine(profile, "opt") }.Where(InScope))
        {
            foreach (var file in Files(parent, token).Where(file => ToolArchives.Contains(file.Extension)))
                Add(ManualTools, file.FullName, file.Length, false, file.Name, "Archive conservée avec vos outils.",
                    "L’outil déjà extrait reste disponible.", "Téléchargez l’archive depuis son site officiel.", []);
            foreach (var path in children[parent].Where(path => KnownTool(Path.GetFileName(path))))
            {
                var checks = new List<GuidedCheck> { new(Attention, "Vérifiez que vos projets n’utilisent plus cet outil.") };
                if ((Environment.GetEnvironmentVariable("PATH") ?? "").Contains(path, StringComparison.OrdinalIgnoreCase))
                    checks.Add(new(Blocking, "Le chemin de recherche des commandes Windows (PATH) dépend encore de cet outil."));
                Add(ManualTools, path, folders[path], true, Path.GetFileName(path), "Outil conservé dans votre dossier personnel.",
                    "Les projets qui en dépendent risquent de ne plus se compiler.", "Réinstallez l’outil depuis son site officiel.", checks);
            }
        }

        progress?.Report(("Paquets Python, Docker et émulateurs…", 0.78));
        foreach (var path in folders.Keys.Where(path => Paths.Equals(Path.GetFileName(path), "pkgs") && HasCondaMarker(path)))
        {
            // Conda hard-links extracted files into active environments. Only loose
            // archive files are eligible, never the entire pkgs directory.
            var archives = Files(path, token).Where(file => file.Name.EndsWith(".conda", StringComparison.OrdinalIgnoreCase)
                || file.Name.EndsWith(".tar.bz2", StringComparison.OrdinalIgnoreCase)).ToArray();
            if (archives.Sum(file => file.Length) < minimumBytes) continue;
            foreach (var file in archives)
                Add(PackageArchives, file.FullName, file.Length, false, file.Name, "Archive téléchargée par Conda.",
                    "Les paquets déjà installés restent disponibles.", "Conda téléchargera l’archive au besoin.", []);
        }

        foreach (var relative in new[] { @"Docker\wsl\data\ext4.vhdx", @"Docker\wsl\disk\docker_data.vhdx", @"Docker\wsl\data\docker_data.vhdx" })
        {
            var path = Path.Combine(local, relative);
            if (!InScope(path) || !GuidedFiles.ExistsLocally(path)) continue;
            try
            {
                Add(DockerDisk, path, GuidedFiles.Allocated(path, exclusive: false), false, "Disque virtuel de Docker",
                    "Disque virtuel utilisé par Docker Desktop avec WSL.", "Vos conteneurs et bases de données peuvent y être stockés.",
                    "Gérez les images et les volumes dans Docker Desktop après avoir sauvegardé vos données.",
                    [new(Blocking, "Ce disque est géré par Docker Desktop. Ne le déplacez pas manuellement.")]);
            }
            catch (Exception error) when (GuidedFiles.Unavailable(error)) { }
        }
        foreach (var path in new[] { Path.Combine(profile, ".android", "avd"), Path.Combine(local, @"Android\Sdk\system-images") })
            if (InScope(path) && folders.TryGetValue(path, out var size))
                Add(Simulators, path, size, true, "Appareils et systèmes Android", "Fichiers utilisés par l’émulateur Android.",
                    "Les applications de test et leurs données locales peuvent disparaître.",
                    "Utilisez Device Manager ou SDK Manager dans Android Studio pour gérer les appareils et les images.",
                    [new(Blocking, "Ces données sont gérées par Android Studio.")]);

        progress?.Report(("Dossiers temporaires…", 0.91));
        foreach (var path in children[temp])
            Add(TemporaryWork, path, folders[path], true, Path.GetFileName(path), "Dossier de travail temporaire d’un programme.",
                "Le programme devra peut-être recommencer une opération.", "Il recréera ce dossier si nécessaire.",
                [new(Attention, "Vérifiez que le programme a terminé son travail.")]);
        token.ThrowIfCancellationRequested();
        progress?.Report(("Terminé", 1));
        return findings.DistinctBy(item => item.Path, Paths).OrderByDescending(item => item.Size).ThenBy(item => item.Path, Paths).ToArray();
    }

    private static bool Personal(string path, string profile)
    {
        var parts = Path.GetRelativePath(profile, path).Split('\\');
        return !parts[0].StartsWith('.') && !Environments.Contains(parts[0]) &&
            !new[] { "AppData", "tools", "opt", "scoop" }.Contains(parts[0], Paths) &&
            !parts.SkipLast(1).Any(name => Paths.Equals(name, ".git") || Paths.Equals(name, "node_modules") || Paths.Equals(name, ".venv"));
    }

    private static bool HasMarker(string path)
    {
        GuidedFiles.RequireLocal(path);
        if (!Markers.TryGetValue(Path.GetFileName(path), out var markers)) return false;
        if (markers.Length == 0) return File.Exists(Path.Combine(path, "pyvenv.cfg"));
        var parent = Path.GetDirectoryName(path)!;
        return markers.Any(marker => marker.StartsWith('*') ? Directory.EnumerateFiles(parent, marker).Any() : File.Exists(Path.Combine(parent, marker)));
    }

    private static bool HasCondaMarker(string path)
    {
        var parent = Path.GetDirectoryName(path);
        return parent is not null && Paths.Equals(Path.GetFileName(path), "pkgs") && Environments.Contains(Path.GetFileName(parent))
            && GuidedFiles.ExistsLocally(Path.Combine(parent, "conda-meta")) && Directory.Exists(Path.Combine(parent, "conda-meta"));
    }

    private static List<FileInfo> Files(string folder, CancellationToken token)
    {
        var files = new List<FileInfo>();
        if (!GuidedFiles.ExistsLocally(folder)) return files;
        try
        {
            foreach (var file in new DirectoryInfo(folder).EnumerateFiles())
            {
                token.ThrowIfCancellationRequested();
                if ((file.Attributes & (FileAttributes.ReparsePoint | ExplorerPaths.Remote)) == 0) files.Add(file);
            }
        }
        catch (Exception error) when (GuidedFiles.Unavailable(error)) { }
        return files;
    }

    private static bool IsInstaller(string name) => InstallExtensions.Contains(Path.GetExtension(name))
        || (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) && (name.Contains("setup", StringComparison.OrdinalIgnoreCase)
            || name.Contains("install", StringComparison.OrdinalIgnoreCase)));

    private static bool KnownTool(string name) => new[] { "jdk", "openjdk", "gcc", "mingw", "flutter", "gnat", "cmake", "gradle", "llvm", "maven" }
        .Any(tool => Paths.Equals(name, tool) || name.StartsWith(tool + "-", StringComparison.OrdinalIgnoreCase));

    internal static string Family(string name) =>
        Regex.Replace(Path.GetFileNameWithoutExtension(name), @"\(\d+\)|[-_ .]*[vV]?\d+([._]\d+)*", "").Trim() + Path.GetExtension(name);
}
