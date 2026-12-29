using System.IO;
using StorageScope.Windows;

internal static class StorageMapTests
{
    internal static void Run(string root, Action<string, Action> test)
    {
        var home = Path.Combine(root, @"Users\Élise");
        test("storage map partitions nested Windows, profile and Git folders without double counting", () =>
        {
            var sizes = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase)
            {
                [root] = 1600,
                [Path.Combine(root, "WINDOWS")] = 350,
                [Path.Combine(root, @"Windows\Temp")] = 50,
                [Path.Combine(root, @"Program Files")] = 100,
                [Path.Combine(root, @"Program Files\Exemple")] = 90,
                [Path.Combine(root, "$Recycle.Bin")] = 60,
                [Path.Combine(root, "Users")] = 1070,
                [home] = 1000,
                [Path.Combine(home, "Documents")] = 500,
                [Path.Combine(home, @"Documents\Projet été")] = 400,
                [Path.Combine(home, @"Documents\Projet été\.git")] = 10,
                [Path.Combine(home, @"Documents\Projet été\lib")] = 40,
                [Path.Combine(home, @"Documents\Projet été\lib\.git")] = 5,
                [Path.Combine(home, "Sauvegardes")] = 20,
                [Path.Combine(home, ".outil")] = 40,
                [Path.Combine(home, ".nuget")] = 80,
                [Path.Combine(home, @".nuget\Paquet")] = 70,
                [Path.Combine(home, @".nuget\Paquet\.git")] = 10,
                [Path.Combine(home, "AppData")] = 360,
                [Path.Combine(home, @"AppData\Local")] = 360,
                [Path.Combine(home, @"AppData\Local\Temp")] = 220,
                [Path.Combine(home, @"AppData\Local\Temp\Rendu")] = 215,
                [Path.Combine(home, @"AppData\Local\Temp\Rendu\Cache")] = 110,
                [Path.Combine(home, @"AppData\Local\Docker")] = 60,
                [Path.Combine(home, @"AppData\Local\pip\Cache")] = 20,
                [Path.Combine(home, @"AppData\Local\Exemple")] = 60,
                [Path.Combine(home, @"AppData\Local\Exemple\Default\Code Cache")] = 30
            };
            var map = StorageMap.Build(Scan(root, sizes), 3000, 1000, default, home);
            StorageMapEntry Entry(string title) => map.Entries.Single(entry => entry.Title == title);
            Require(map.Used == 2000 && map.Entries.Sum(entry => entry.Bytes) == map.Used);
            Require(Entry("Windows").Bytes == 300 && Entry("Applications").Bytes == 100);
            Require(Entry("Corbeille").Bytes == 60 && Entry("Autres comptes et dossier partagé").Bytes == 70);
            Require(Entry("Vos fichiers").Bytes == 120 && Entry("Données des applications").Bytes == 70);
            Require(Entry("Vos fichiers").Parts.Contains(new StorageMapPart(Path.Combine(home, "Sauvegardes"), 20)));
            Require(Entry("Outils de programmation").Bytes == 140 && Entry("Caches et journaux").Bytes == 50);
            Require(Entry("Outils de programmation").Parts.Any(part => part.Note?.Contains("Docker") == true));
            Require(Entry("Travail temporaire").Bytes == 270 && Entry("Travail temporaire").Parts[0].Bytes == 215);
            Require(Entry("Projets de programmation").Parts.Single() == new StorageMapPart(Path.Combine(home, @"Documents\Projet été"), 400));
            Require(Entry("Autres dossiers").Bytes == 20);
            Require(map.Entries[^1] is { Bytes: 400, Parts.Count: 0, Title: "Non visible pour StorageScope" });
            Require(map.Entries.All(entry => entry.Glyph.Length == 1 && entry.Explanation.Length > 0));
        });

        test("storage map keeps the full external drive total and shows its eight largest folders", () =>
        {
            const string drive = @"Z:\";
            var sizes = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase) {
                [drive] = 130, [@"Z:\Dossier\Projet"] = 10, [@"Z:\Dossier\Projet\.git"] = 0,
                [@"Z:\Dossier"] = 10, [@"X:\Autre"] = 900
            };
            for (var i = 12; i > 0; i--) sizes[Path.Combine(drive, $"Dossier-{i:D2}")] = 10;
            var map = StorageMap.Build(Scan(drive, sizes), 230, 100, default, @"C:\Users\Élise");
            Require(map.Entries.Count == 2 && map.Entries[1].Title == "Projets de programmation");
            Require(map.Entries[0] is { Bytes: 120, Parts.Count: 8, Title: "Autres dossiers" });
            Require(map.Entries[0].Parts[0].Path == @"Z:\Dossier-01" && map.Entries[0].Parts[^1].Path == @"Z:\Dossier-08");
        });

        test("storage map tolerates unmeasured space and honours cancellation before reading the scan", () =>
        {
            var scan = Scan(root, new() { [root] = 0 });
            Require(StorageMap.Build(scan, 20, 10, default, home).Entries.Single() is { Bytes: 10, Parts.Count: 0 });
            Require(StorageMap.Build(scan, 0, 0, default, home).Entries.Count == 0);
            try { StorageMap.Build(scan, 0, 0, new CancellationToken(true), home); }
            catch (OperationCanceledException) { return; }
            throw new InvalidOperationException("Cancelled map was published.");
        });
    }

    private static ScanResult Scan(string root, Dictionary<string, long> sizes) => new()
    {
        Root = root, DirectorySizes = sizes, LargestFiles = [], Categories = [], CleanupCandidates = [],
        IdentifiedBytes = sizes[root], DirectoriesScanned = sizes.Count, FilesScanned = 0, AccessErrors = 0
    };

    private static void Require(bool value)
    {
        if (!value) throw new InvalidOperationException("Storage map group, total or detail does not match the scan.");
    }
}
