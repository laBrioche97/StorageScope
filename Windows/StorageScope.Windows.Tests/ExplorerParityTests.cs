using System.IO;
using StorageScope.Windows;

internal static class ExplorerParityTests
{
    internal static void Run(string fixtureRoot, Action<string, Action> test)
    {
        var root = Path.Combine(fixtureRoot, "disque-externe");
        var directory = Path.Combine(root, "Créations", "Été");
        var file = Path.Combine(directory, "échantillon.bin");
        var other = Path.Combine(root, "Cre\u0301ations");
        Directory.CreateDirectory(directory);
        Directory.CreateDirectory(other);
        File.WriteAllBytes(file, new byte[17]);
        File.WriteAllBytes(Path.Combine(other, "données"), new byte[31]);
        ScanResult Scan() => new ScanService().ScanAsync(root, new Progress<ScanProgress>(), default).GetAwaiter().GetResult();
        var result = Scan();
        var index = new FolderIndex(result);
        var store = new ExplorerIndexStore(Path.Combine(fixtureRoot, "index-fixture"));
        const string volume = "volume-a";
        test("accented folder keys remain distinct on disk, in bubbles and in persisted navigation", () =>
        {
            Require(result.FilesScanned == 2 && result.IdentifiedBytes == 48);
            Require(index.Frame(root, default).Circles.Count == 2);
            store.Save(volume, index, default);
            var restored = store.Load(volume, root, default)!;
            Require(restored.Sizes[directory] == 17 && restored.Sizes[other] == 31);
            var entries = DirectoryBrowser.BrowseAsync(directory, restored.Sizes, default).GetAwaiter().GetResult();
            Require(entries.Single().Path == file && entries[0].Size == 17);
            Require(restored.Frame(directory + "\\", entries, 10, default).Total == 17);
            Require(store.Load("volume-b", root, default) is null);
            var remounted = Path.Combine(fixtureRoot, "autre-lettre");
            Require(store.Load(volume, remounted, default)!.Sizes[Path.Combine(remounted, "Créations", "Été")] == 17);
        });
        test("an interrupted snapshot preserves the previous generation and a truncated one is ignored", () =>
        {
            using var stop = new CancellationTokenSource();
            stop.Cancel();
            try { store.Save(volume, index, stop.Token); throw new Exception("cancelled save completed"); }
            catch (OperationCanceledException) { }
            Require(store.Load(volume, root, default)!.Sizes[root] == 48);
            using (var stream = File.OpenWrite(store.Location(volume))) stream.SetLength(10);
            Require(store.Load(volume, root, default) is null);
        });
        test("a root event reads only direct files, then child events propagate their difference once", () =>
        {
            File.WriteAllBytes(file, new byte[54]);
            var direct = Path.Combine(root, "direct.bin");
            File.WriteAllBytes(direct, new byte[23]);
            var first = index.Refresh([root, root, direct], default);
            Require(first.Sizes[root] == 71 && first.Sizes[directory] == 17);
            var changed = first.Refresh([file, file, direct, root], default);
            Require(changed.Sizes[root] == 108 && changed.Sizes[directory] == 54);
            Require(index.Sizes[root] == 48 && changed.Sizes[root] == Scan().IdentifiedBytes);
            using var stop = new CancellationTokenSource();
            stop.Cancel();
            try { changed.Refresh([root], stop.Token); throw new Exception("cancelled refresh completed"); }
            catch (OperationCanceledException) { }
        });
        test("new subtrees and moved branches cannot leave stale totals on a removable volume", () =>
        {
            var fresh = new FolderIndex(Scan());
            var renamed = Path.Combine(root, "déplacé");
            if (!DeletionSafetyPolicy.IsWithin(other, fixtureRoot) || !DeletionSafetyPolicy.IsWithin(renamed, fixtureRoot))
                throw new InvalidOperationException("Bad fixture root.");
            Directory.Move(other, renamed);
            var moved = fresh.Refresh([other, renamed], default);
            Require(!moved.Sizes.ContainsKey(other) && moved.Sizes[renamed] == 31);
            Require(moved.Frame(root, default).Circles.Any(item => item.Path == renamed));
            Require(moved.Sizes[root] == fresh.Sizes[root]);
            Directory.CreateDirectory(other);
            File.WriteAllBytes(Path.Combine(other, "remplacement"), new byte[49]);
            var replaced = fresh.Refresh([other], default, new HashSet<string> { other });
            Require(replaced.Sizes[other] == 49 && replaced.Sizes[root] == Scan().IdentifiedBytes);
        });
        test("online-only entries stay visible without contributing remote bytes or becoming traversable", () =>
        {
            foreach (var flag in new[] { FileAttributes.Offline, (FileAttributes)0x40000, (FileAttributes)0x400000 })
                Require(ExplorerPaths.IsOnlineOnly(flag | FileAttributes.ReparsePoint));
            Require(!ExplorerPaths.IsOnlineOnly(FileAttributes.Normal));
            var remote = Directory.CreateDirectory(Path.Combine(root, "Nuage"));
            File.WriteAllBytes(Path.Combine(remote.FullName, "distante.bin"), new byte[16]);
            var attributes = remote.Attributes;
            try
            {
                remote.Attributes = attributes | FileAttributes.Offline;
                var listing = DirectoryBrowser.BrowseAsync(root, null, default).GetAwaiter().GetResult();
                var placeholder = listing.Single(entry => entry.Path == remote.FullName);
                Require(placeholder.IsOnlineOnly && !placeholder.HasKnownSize && placeholder.DisplaySize.Contains("ligne"));
                Require(!Scan().DirectorySizes.ContainsKey(remote.FullName));
                try { ExplorerPaths.RequireLocal(Path.Combine(remote.FullName, "distante.bin")); throw new Exception("cloud traversal accepted"); }
                catch (IOException error) { Require(error.Message.Contains("en ligne uniquement")); }
            }
            finally { remote.Attributes = attributes; }
        });
        test("a live volume watcher detects a changed root file without a manual refresh", () =>
        {
            using var watch = new ExplorerWatch(root);
            var direct = Path.Combine(root, "écriture.bin");
            File.WriteAllBytes(direct, new byte[200]);
            Require(SpinWait.SpinUntil(() => watch.Take(out _).Contains(direct), TimeSpan.FromSeconds(5)));
            Require(!watch.Missed);
        });
        test("a changed branch leaves unrelated warm folders and their scroll positions intact", () =>
        {
            var cache = new ExplorerSessionCache();
            var view = ExplorerViewSnapshot.Create([], null, "layout", [], 56);
            var rootKey = "volume|1|" + root;
            var key = "volume|1|" + directory;
            cache.Put(rootKey, view);
            cache.Put(key, view);
            cache.Put(key + "-other", view);
            cache.Invalidate([file]);
            Require(cache.Get(rootKey) is null && cache.Get(key) is null && cache.Get(key + "-other")?.Scroll == 56);
            Require(cache.Bytes == view.Cost);
        });
    }

    private static void Require(bool value)
    {
        if (!value) throw new InvalidOperationException("Explorer persistence, refresh or placeholder regression.");
    }
}
