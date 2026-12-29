using System.IO;

namespace StorageScope.Windows;

internal sealed record StorageMapPart(string Path, long Bytes, string? Note = null);
internal sealed record StorageMapEntry(string Title, string Explanation, string Glyph, long Bytes, IReadOnlyList<StorageMapPart> Parts);

internal sealed record StorageMap(long Capacity, long Available, IReadOnlyList<StorageMapEntry> Entries)
{
    public long Used => Math.Max(0, Capacity - Available);

    private sealed record Group(string Title, string Explanation, string Glyph);
    private static readonly Group SystemFiles = new("Windows", "Le système, ses mises à jour et ses fichiers de travail. Laissez Windows les gérer.", "\uE713");
    private static readonly Group Applications = new("Applications", "Les programmes installés se désinstallent dans « Applications et jeux ».", "\uE71D");
    private static readonly Group Data = new("Données des applications", "Vos applications y enregistrent leurs réglages, bibliothèques et données locales.", "\uE7B8");
    private static readonly Group Tools = new("Outils de programmation", "Compilateurs, émulateurs, Python, Node, Docker et autres outils de développement.", "\uE90F");
    private static readonly Group Projects = new("Projets de programmation", "Les dossiers suivis par Git, avec les fichiers produits lors de la compilation.", "\uE943");
    private static readonly Group Personal = new("Vos fichiers", "Bureau, Documents, Téléchargements, photos, musique et autres dossiers personnels, hors projets.", "\uE8A5");
    private static readonly Group Temporary = new("Travail temporaire", "Dossiers créés par des programmes le temps d’un travail, parfois oubliés.", "\uE823");
    private static readonly Group Caches = new("Caches et journaux", "Copies temporaires et fichiers de diagnostic créés par les applications.", "\uE72C");
    private static readonly Group Trash = new("Corbeille", "Les fichiers supprimés occupent encore de l’espace tant que la Corbeille n’est pas vidée.", "\uE74D");
    private static readonly Group Shared = new("Autres comptes et dossier partagé", "Fichiers des autres utilisateurs et documents partagés sur ce PC.", "\uE716");
    private static readonly Group Other = new("Autres dossiers", "Fichiers et dossiers en dehors des emplacements reconnus.", "\uE8B7");
    private static readonly Group Unmeasured = new("Non visible pour StorageScope", "Cet espace peut contenir des fichiers protégés, des points de restauration ou des données du système de fichiers.", "\uE72E");
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;
    private static readonly HashSet<string> CacheNames = new(Paths) { "Cache", "Code Cache", "GPUCache", "cache2", "Logs" };
    private static readonly string[] ToolFolders = [
        ".cargo", ".rustup", ".npm", ".nvm", ".pnpm-store", ".yarn", ".bun", ".deno", ".gradle", ".m2", ".android",
        ".conda", ".pyenv", ".docker", ".vscode", ".cursor", ".dotnet", ".nuget", ".pub-cache", ".expo", ".ollama",
        ".vagrant.d", ".codex", ".claude", ".p2", ".codeium", "go", "anaconda3", "miniconda3", "miniforge3", "mambaforge"
    ];

    // Work entirely from one scan, including the Git markers. Never revisit a disconnected
    // disk or open a cloud placeholder while preparing the map.
    internal static StorageMap Build(ScanResult scan, long capacity, long available, CancellationToken token, string? home = null)
    {
        token.ThrowIfCancellationRequested();
        var root = Path.TrimEndingDirectorySeparator(scan.Root);
        var prefix = Path.EndsInDirectorySeparator(root) ? root : root + Path.DirectorySeparatorChar;
        home = Path.TrimEndingDirectorySeparator(home ?? DeletionSafetyPolicy.Home);
        var hasProfile = Paths.Equals(home, root) || home.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
        var appDataPrefix = Path.Combine(home, @"AppData\");
        var tempPrefix = Path.Combine(home, @"AppData\Local\Temp\");
        var rules = new Dictionary<string, Group>(Paths);
        var containers = new Dictionary<string, Group>(Paths) { [root] = Other };
        var notes = new Dictionary<string, string>(Paths);

        void Rule(string path, Group group, bool split = false, string? note = null)
        {
            rules[path] = group;
            if (split) containers[path] = group;
            if (note != null) notes[path] = note;
        }

        Rule(Path.Combine(root, "$Recycle.Bin"), Trash);
        Rule(Path.Combine(root, "System Volume Information"), SystemFiles);
        Rule(Path.Combine(root, "WindowsApps"), Applications);
        Rule(Path.Combine(root, "XboxGames"), Applications, split: true);
        Rule(Path.Combine(root, "SteamLibrary"), Applications);
        if (hasProfile || Paths.Equals(root, Path.GetPathRoot(Environment.SystemDirectory)))
        {
            foreach (var name in new[] { "Windows", "Recovery", "Boot", "Windows.old", "$WINDOWS.~BT" })
                Rule(Path.Combine(root, name), SystemFiles);
            foreach (var name in new[] { "Program Files", "Program Files (x86)" })
            {
                var programs = Path.Combine(root, name);
                Rule(programs, Applications, split: true);
                foreach (var tool in new[] { "dotnet", "Microsoft Visual Studio", "Android", "Java", "nodejs", "Docker" })
                    Rule(Path.Combine(programs, tool), Tools);
            }
            Rule(Path.Combine(root, "ProgramData"), Data, split: true);
            Rule(Path.Combine(root, @"ProgramData\Package Cache"), Caches, note: "Ces fichiers peuvent servir à réparer ou désinstaller des programmes.");
            Rule(Path.Combine(root, @"Windows\Temp"), Temporary, split: true);
            Rule(Path.Combine(root, @"Windows\Logs"), Caches);
            Rule(Path.Combine(root, "PerfLogs"), Caches);
            Rule(Path.Combine(root, "Users"), Shared);
        }
        if (hasProfile)
        {
            Rule(home, Personal, split: true, note: "Fichiers rangés directement dans votre dossier personnel.");
            foreach (var name in ToolFolders) Rule(Path.Combine(home, name), Tools);
            Rule(Path.Combine(home, ".cache"), Caches);
            Rule(Path.Combine(home, "AppData"), Data);
            var local = Path.Combine(home, @"AppData\Local");
            foreach (var name in new[] { "Local", "LocalLow", "Roaming" })
                Rule(Path.Combine(home, "AppData", name), Data, split: true);
            Rule(Path.Combine(local, "Temp"), Temporary, split: true);
            Rule(Path.Combine(local, "Programs"), Applications, split: true);
            Rule(Path.Combine(local, "Android"), Tools);
            Rule(Path.Combine(local, "Docker"), Tools, note: "Contient les disques virtuels de Docker. Gérez-les depuis Docker Desktop.");
            Rule(Path.Combine(local, "wsl"), Tools, note: "Contient les distributions Linux de WSL.");
            Rule(Path.Combine(home, @"AppData\Roaming\Apple Computer\MobileSync"), Data, note: "Contient vos sauvegardes d’iPhone et d’iPad.");
            foreach (var name in new[] { "CrashDumps", "npm-cache", @"pip\Cache", @"Microsoft\Windows\INetCache", @"Microsoft\Windows\WER" })
                Rule(Path.Combine(local, name), Caches);
        }

        var regions = new Dictionary<string, (Group Group, long Bytes)>(Paths)
        {
            [root] = (rules.GetValueOrDefault(root, Other), Math.Max(0, scan.IdentifiedBytes))
        };
        var projects = new List<string>();
        var parentGroups = containers.GetAlternateLookup<ReadOnlySpan<char>>();
        var cacheNames = CacheNames.GetAlternateLookup<ReadOnlySpan<char>>();
        foreach (var (key, bytes) in scan.DirectorySizes)
        {
            token.ThrowIfCancellationRequested();
            var path = Path.TrimEndingDirectorySeparator(key);
            if (Paths.Equals(path, root))
            {
                regions[root] = (regions[root].Group, Math.Max(0, bytes));
                continue;
            }
            if (!path.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) continue;
            var parent = Path.GetDirectoryName(path.AsSpan());
            if (path.EndsWith(@"\.git", StringComparison.OrdinalIgnoreCase))
            {
                if (!path.Contains(@"\node_modules\", StringComparison.OrdinalIgnoreCase)) projects.Add(parent.ToString());
                continue;
            }
            if (bytes <= 0) continue;
            if (!rules.TryGetValue(path, out var group))
            {
                var name = Path.GetFileName(path.AsSpan());
                if (hasProfile && path.StartsWith(appDataPrefix, StringComparison.OrdinalIgnoreCase)
                    && cacheNames.Contains(name) && !path.StartsWith(tempPrefix, StringComparison.OrdinalIgnoreCase))
                    group = Caches;
                else if (!parentGroups.TryGetValue(parent, out group)) continue;
                else if (group == Personal && name.StartsWith(".")) group = Data;
            }
            regions[path] = (group, bytes);
        }

        string NearestRegion(string path)
        {
            while (!regions.ContainsKey(path)) path = Path.GetDirectoryName(path)!;
            return path;
        }

        // Classify only the outer working copy. A dependency, a tool or a repository
        // embedded in another project belongs to the enclosing folder.
        foreach (var path in projects.OrderBy(path => path.Length))
        {
            token.ThrowIfCancellationRequested();
            if (Paths.Equals(path, root) || Paths.Equals(path, home)) continue;
            var owner = regions[NearestRegion(path)].Group;
            if (owner != Personal && (owner != Other || hasProfile)) continue;
            if (scan.DirectorySizes.TryGetValue(path, out var bytes) && bytes > 0) regions[path] = (Projects, bytes);
        }

        // DirectorySizes contains inclusive totals. Subtract each classified subtree
        // once, from its closest classified parent, before combining the groups.
        var own = regions.ToDictionary(pair => pair.Key, pair => pair.Value.Bytes, Paths);
        foreach (var (path, region) in regions)
        {
            token.ThrowIfCancellationRequested();
            if (Paths.Equals(path, root)) continue;
            var parent = NearestRegion(Path.GetDirectoryName(path)!);
            own[parent] = Math.Max(0, own[parent] - region.Bytes);
        }

        var entries = new List<StorageMapEntry>();
        foreach (var set in own.Where(item => item.Value > 0).GroupBy(item => regions[item.Key].Group))
        {
            token.ThrowIfCancellationRequested();
            var bytes = set.Aggregate(0L, (sum, item) => sum + Math.Min(long.MaxValue - sum, item.Value));
            var parts = set.OrderByDescending(item => item.Value).ThenBy(item => item.Key, Paths).Take(8)
                .Select(item => new StorageMapPart(item.Key, item.Value, notes.GetValueOrDefault(item.Key))).ToArray();
            entries.Add(new(set.Key.Title, set.Key.Explanation, set.Key.Glyph, bytes, parts));
        }
        entries.Sort((left, right) => right.Bytes.CompareTo(left.Bytes));
        var map = new StorageMap(Math.Max(0, capacity), Math.Max(0, available), entries);
        var missing = map.Used - regions[root].Bytes;
        if (missing > 0) entries.Add(new(Unmeasured.Title, Unmeasured.Explanation, Unmeasured.Glyph, missing, []));
        return map;
    }
}
