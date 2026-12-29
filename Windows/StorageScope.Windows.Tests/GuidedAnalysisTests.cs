using System.Buffers.Binary;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using StorageScope.Windows;
using static StorageScope.Windows.GuidedFindingKind;

internal static class GuidedAnalysisTests
{
    internal static void Run(string root, Action<string, Action> test)
    {
        const int threshold = 65536;
        var home = Path.Combine(root, "guided", "Élise");
        string At(string relative) => Path.Combine(home, relative);
        void Write(string relative, string? content = null)
        {
            var path = At(relative);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            if (content is not null) File.WriteAllText(path, content);
            else File.WriteAllBytes(path, new byte[threshold * 2]);
        }

        ScanResult Scan(string? scope = null)
        {
            var sizes = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
            foreach (var file in Directory.EnumerateFiles(home, "*", SearchOption.AllDirectories))
                for (var dir = Path.GetDirectoryName(file); dir is not null && DeletionSafetyPolicy.IsWithin(dir, home); dir = Path.GetDirectoryName(dir))
                    sizes[dir] = sizes.GetValueOrDefault(dir) + new FileInfo(file).Length;
            return new ScanResult {
                Root = scope ?? home, DirectorySizes = sizes, LargestFiles = [], Categories = [], CleanupCandidates = [],
                IdentifiedBytes = sizes[home], DirectoriesScanned = sizes.Count, FilesScanned = 0, AccessErrors = 0
            };
        }
        IReadOnlyList<GuidedFinding> Analyze() => GuidedCleanupAnalyzer.Analyze(Scan(), default, home: home, minimumBytes: threshold);

        test("guided findings require a project marker, explain exports and reject tracked source files", () =>
        {
            Write(@"Projet\Exemple.csproj", "<Project/>");
            Write(@"Projet\bin\Exemple.exe");
            Write(@"Jeu\CMakeLists.txt", "project(Test)");
            Write(@"Jeu\build\classes\test.obj");
            Write(@"Jeu\build\release\test.msi");
            Write(@"Documents\build\notes.txt");
            Write(@"Site\package.json", "{}");
            Write(@"Site\dist\source.js");
            Write(@"Site\.git\index", "");
            File.WriteAllBytes(At(@"Site\.git\index"), Index("dist/source.js"));
            var items = Analyze();
            Require(items.Count == 3 && items.All(item => item.Kind == ProjectOutput && item.CanSelect));
            Require(items.Any(item => item.Path == At(@"Projet\bin")));
            Require(items.Single(item => item.Path == At(@"Jeu\build\release")).Checks.Any(check => check.Text.Contains("test.msi")));
            var bin = items.Single(item => item.Path == At(@"Projet\bin"));
            GuidedCleanupAnalyzer.Revalidate(bin, default);
            Write(@"Projet\.git\index", "corrupt");
            Reject(() => GuidedCleanupAnalyzer.Revalidate(bin, default));
            Require(Analyze().Single(item => item.Path == bin.Path).IsBlocked);
            File.WriteAllBytes(At(@"Projet\.git\index"), Index("bin/Exemple.exe"));
            Reject(() => GuidedCleanupAnalyzer.Revalidate(bin, default));
            Require(!Analyze().Any(item => item.Path == bin.Path));
        });

        test("guided installers exclude portable executables, distinguish families and recheck locks before recycle", () =>
        {
            Write(@"Downloads\Éditeur-2.0.msi");
            Write(@"Desktop\Éditeur-1.0.msi");
            Write(@"Downloads\ProgrammePortable.exe");
            Write(@"Downloads\Logiciel-Setup.exe");
            File.SetLastWriteTimeUtc(At(@"Desktop\Éditeur-1.0.msi"), DateTime.UtcNow.AddDays(-10));
            var items = Analyze().Where(item => item.Kind == Installers).ToList();
            Require(items.Count == 3 && items.All(item => item.CanSelect && item.Size > 0));
            var old = items.Single(item => item.Path == At(@"Desktop\Éditeur-1.0.msi"));
            Require(old.Checks.Any(check => check.Text.Contains("Éditeur-2.0.msi")));
            var entry = new ScanEntry(old.Path, old.Title, old.Size, false, null, StorageCategory.ArchivesInstallers);
            var plan = CleanupOperations.Prepare([entry], [old.Candidate], default);
            Require(plan.Ready.Count == 1);
            using (File.Open(old.Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                Require(Analyze().Single(item => item.Path == old.Path).IsBlocked);
                var moved = false;
                var outcome = CleanupOperations.ExecuteAsync(plan.Ready, new Progress<int>(), default, _ => moved = true, _ => { },
                    (_, token) => GuidedCleanupAnalyzer.Revalidate(old, token)).GetAwaiter().GetResult();
                Require(!moved && outcome.Single().Status == "échec");
            }
            File.AppendAllText(old.Path, "changed");
            Reject(() => GuidedCleanupAnalyzer.Revalidate(old, default));
        });

        test("guided cleanup blocks cloud, sensitive material and recent work but permits an old temporary directory", () =>
        {
            Write(@"Cloud\package.json", "{}");
            Write(@"Cloud\node_modules\fixture.js");
            Write(@"Secrets\package.json", "{}");
            Write(@"Secrets\build\signing.pfx");
            Write(@"AppData\Local\Temp\Actif\work.dat");
            Write(@"AppData\Local\Temp\Ancien\work.dat");
            var old = At(@"AppData\Local\Temp\Ancien");
            File.SetLastWriteTimeUtc(Path.Combine(old, "work.dat"), DateTime.UtcNow.AddDays(-10));
            Directory.SetLastWriteTimeUtc(old, DateTime.UtcNow.AddDays(-10));
            var original = Environment.GetEnvironmentVariable("OneDrive");
            try
            {
                Environment.SetEnvironmentVariable("OneDrive", At("Cloud"));
                var items = Analyze();
                Require(items.Single(item => item.Path == At(@"Cloud\node_modules")).IsBlocked);
                Require(items.Single(item => item.Path == At(@"Secrets\build")).IsBlocked);
                Require(items.Single(item => item.Path == At(@"AppData\Local\Temp\Actif")).IsBlocked);
                var allowed = items.Single(item => item.Path == old);
                Require(allowed.Kind == TemporaryWork && allowed.CanSelect);
                GuidedCleanupAnalyzer.Revalidate(allowed, default);
                Environment.SetEnvironmentVariable("OneDrive", old);
                Reject(() => GuidedCleanupAnalyzer.Revalidate(allowed, default));
            }
            finally { Environment.SetEnvironmentVariable("OneDrive", original); }
        });

        test("guided Windows tools, Conda archives, Docker and Android stay in the analyzed profile", () =>
        {
            Write(@"tools\jdk-21\bin\java.exe");
            Write(@"tools\notes\text.txt");
            Write(@"miniconda3\conda-meta\history", "test");
            Write(@"miniconda3\pkgs\paquet.conda", new string('a', threshold / 2));
            Write(@"miniconda3\pkgs\ancien.tar.bz2", new string('b', threshold / 2));
            Write(@"miniconda3\pkgs\paquet\library.dll");
            Write(@"AppData\Local\Docker\wsl\disk\docker_data.vhdx");
            Write(@".android\avd\test.avd\userdata.bin");
            var items = Analyze();
            Require(items.Single(item => item.Kind == ManualTools).Path == At(@"tools\jdk-21"));
            Require(items.Count(item => item.Kind == PackageArchives && !item.IsDirectory && item.CanSelect) == 2);
            Require(items.Single(item => item.Kind == DockerDisk).IsBlocked && items.Single(item => item.Kind == Simulators).IsBlocked);
            Require(GuidedCleanupAnalyzer.Analyze(Scan(Path.Combine(root, "other")), default, home: home, minimumBytes: threshold).Count == 0);
        });

        test("guided Git copies stay protected with local-only branches, stashes and redacted remote credentials", () =>
        {
            foreach (var name in new[] { "Ancien", "Courant" })
            {
                Write(name + @"\src\app.js");
                Write(name + @"\.git\config", "[remote \"origin\"]\nurl = " + (name == "Courant" ?
                    "https://user:fixture-token@example.invalid/owner/repo.git?password=hidden" : "git@example.invalid:owner/repo.git"));
                Write(name + @"\.git\HEAD", "ref: refs/heads/main");
                Write(name + @"\.git\refs\heads\main", new string('a', 40));
                Write(name + @"\.git\refs\remotes\origin\main", new string('b', 40));
                Write(name + @"\.git\refs\stash", new string('c', 40));
                File.WriteAllBytes(At(name + @"\.git\index"), Index("src/app.js"));
            }
            Require(GuidedGit.Describe(At("Courant"))?.Remote == "example.invalid/owner/repo");
            var copies = Analyze().Where(item => item.Kind == ProjectCopies).ToList();
            Require(copies.Count == 2 && copies.All(item => !item.CanSelect && item.Checks.Any(c => c.Text.Contains("stash"))
                && item.Checks.Any(c => c.Text.Contains("branche distante")) && !item.Summary.Contains("fixture-token")));
        });

        test("guided totals exclude nested or repeated entries and an interrupted analysis publishes nothing", () =>
        {
            var items = Analyze();
            var folder = items.First(item => item.IsDirectory && item.CanSelect);
            var child = folder with { Candidate = folder.Candidate with { Path = Path.Combine(folder.Path, "child"), IsDirectory = false } };
            Require(GuidedCleanupAnalyzer.Bytes([child, folder, child, folder]) == folder.Size);
            try { GuidedCleanupAnalyzer.Analyze(Scan(), new CancellationToken(true), home: home); }
            catch (OperationCanceledException) { return; }
            throw new InvalidOperationException("The guided analysis ignored cancellation.");
        });
    }

    private static byte[] Index(string name)
    {
        var path = Encoding.UTF8.GetBytes(name);
        var index = new byte[12 + ((62 + path.Length) / 8 + 1) * 8 + 20];
        "DIRC"u8.CopyTo(index);
        BinaryPrimitives.WriteInt32BigEndian(index.AsSpan(4), 2);
        BinaryPrimitives.WriteInt32BigEndian(index.AsSpan(8), 1);
        BinaryPrimitives.WriteInt32BigEndian(index.AsSpan(12 + 24), 0x81a4);
        BinaryPrimitives.WriteUInt16BigEndian(index.AsSpan(12 + 60), (ushort)path.Length);
        path.CopyTo(index, 12 + 62);
        SHA1.HashData(index.AsSpan(0, index.Length - 20)).CopyTo(index, index.Length - 20);
        return index;
    }

    private static void Reject(Action action)
    {
        try { action(); } catch (IOException) { return; }
        throw new InvalidOperationException("An unsafe guided action was permitted.");
    }

    private static void Require(bool condition, [System.Runtime.CompilerServices.CallerLineNumber] int line = 0)
    {
        if (!condition) throw new InvalidOperationException($"Unexpected guided analysis result at line {line}.");
    }
}
