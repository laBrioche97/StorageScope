using System.IO;
using System.Windows.Threading;

namespace StorageScope.Windows;

// Keep one pending path per changed parent and a bounded queue even during
// large installs. A lost notification invalidates freshness for this volume.
internal sealed class ExplorerWatch : IDisposable
{
    private readonly FileSystemWatcher _watcher;
    private readonly CancellationTokenSource _stop = new();
    private readonly Dictionary<string, string> _changes = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _removed = new(StringComparer.OrdinalIgnoreCase);
    internal CancellationToken Token => _stop.Token;
    internal string Root => _watcher.Path;
    internal FolderIndex? Index { get; set; }
    internal volatile bool Missed;

    internal ExplorerWatch(string root)
    {
        _watcher = new(root) { IncludeSubdirectories = true, InternalBufferSize = 65536,
            NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size };
        _watcher.Created += Changed;
        _watcher.Changed += Changed;
        _watcher.Deleted += Changed;
        _watcher.Renamed += (_, e) => { Add(e.OldFullPath, removed: true); Add(e.FullPath); };
        _watcher.Error += (_, _) => Missed = true;
        try { _watcher.EnableRaisingEvents = true; }
        catch { _watcher.Dispose(); throw; }
    }

    private void Changed(object sender, FileSystemEventArgs e) => Add(e.FullPath, e.ChangeType == WatcherChangeTypes.Deleted);
    internal void Add(string path, bool removed = false)
    {
        if (path.StartsWith(ExplorerIndexStore.DefaultDirectory, StringComparison.OrdinalIgnoreCase)) return;
        var parent = Path.GetDirectoryName(path) ?? Root;
        lock (_changes)
        {
            if (_changes.Count + _removed.Count >= 4096) { Missed = true; return; }
            _changes[parent] = path;
            if (removed && Index?.Sizes.ContainsKey(path) != false) _removed.Add(path);
        }
    }
    internal string[] Take(out HashSet<string> removed)
    {
        lock (_changes)
        {
            removed = new HashSet<string>(_removed, StringComparer.OrdinalIgnoreCase);
            _removed.Clear();
            var result = _changes.Values.ToArray();
            _changes.Clear();
            return result;
        }
    }
    public void Dispose()
    {
        _stop.Cancel();
        _watcher.Dispose();
        _stop.Dispose();
    }
}

public partial class MainWindow
{
    private readonly ExplorerIndexStore _indexStore = new(ExplorerIndexStore.DefaultDirectory);
    private readonly Dictionary<string, ExplorerWatch> _watches = [];
    private readonly DispatcherTimer _indexTimer = new(DispatcherPriority.Background) { Interval = TimeSpan.FromSeconds(4) };
    private bool _restoredNavigation;
    private bool _updatingIndex;
    private bool _lostEvents;
    private CancellationTokenSource? _restoreIndex;
    private string IndexStatus => _restoredNavigation ? " · Dernière analyse enregistrée, tailles à vérifier"
        : _lostEvents ? " · Suivi incomplet, relancez l’analyse" : "";

    private void BeginExplorerScan(DriveChoice drive)
    {
        _restoreIndex?.Cancel();
        _lostEvents = false;
        if (IsPreviewMode) return;
        if (_watches.Remove(drive.Identity, out var previous))
        {
            if (previous.Index is { } last && last.Root == drive.Root)
            {
                _restoredNavigation = true;
                _savedNavigation = last;
            }
            previous.Dispose();
        }
        try { _watches[drive.Identity] = new ExplorerWatch(drive.Root); }
        catch (Exception error) when (error is IOException or ArgumentException or UnauthorizedAccessException
            or System.ComponentModel.Win32Exception or System.Security.SecurityException or NotSupportedException)
        { _lostEvents = true; Diagnostics.Write("suivi-stockage", error); }
        if (_restoredNavigation && _savedNavigation is not null && _savedNavigation.Root == drive.Root)
        {
            _folderIndex = _savedNavigation;
            SetExplorerLoading(false);
            _ = RefreshExplorerAfterScanAsync(drive.Root);
        }
    }

    private void CommitExplorerScan(DriveChoice drive, ScanResult result)
    {
        _restoredNavigation = false;
        _savedNavigation = null;
        InvalidateExplorerCache();
        _storageResults[drive.Identity] = result;
        if (IsPreviewMode || _folderIndex is not { } index) return;
        if (_watches.TryGetValue(drive.Identity, out var watch)) watch.Index = index;
        // A drive letter alone is not a persistent identity for removable media.
        if (drive.Identity == drive.Root) return;
        var token = watch?.Token ?? CancellationToken.None;
        _ = Task.Run(() =>
        {
            try { _indexStore.Save(drive.Identity, index, token); }
            catch (OperationCanceledException) { }
            catch (Exception error) when (error is IOException or ArgumentException or UnauthorizedAccessException)
            { Diagnostics.Write("enregistrement-index", error); }
        });
    }

    private void EndExplorerScan()
    {
        if (_closing || _storageIdentity is null || IsPreviewMode) return;
        if (_watches.TryGetValue(_storageIdentity, out var watch) && watch.Index is null)
        {
            _watches.Remove(_storageIdentity);
            watch.Dispose();
        }
        if (_folderIndex is null && _restoredNavigation && _savedNavigation is { } saved
            && DrivePicker.SelectedItem is DriveChoice drive && drive.Root == saved.Root)
        {
            _folderIndex = saved;
            _ = RefreshExplorerAfterScanAsync(saved.Root);
        }
    }

    private FolderIndex? _savedNavigation;
    private async Task RestoreNavigationAsync(DriveChoice drive, int generation)
    {
        if (IsPreviewMode || drive.Identity == drive.Root || _scanning) return;
        using var cancellation = new CancellationTokenSource();
        _restoreIndex?.Cancel();
        _restoreIndex = cancellation;
        try
        {
            var index = await Task.Run(() => _indexStore.Load(drive.Identity, drive.Root, cancellation.Token), cancellation.Token);
            if (index is null || _closing || generation != _storageGeneration || _scanning || cancellation.IsCancellationRequested) return;
            _folderIndex = _savedNavigation = index;
            _restoredNavigation = true;
        }
        catch (OperationCanceledException) { }
        finally { if (ReferenceEquals(_restoreIndex, cancellation)) _restoreIndex = null; }
    }

    private void InvalidateAfterTrash(IEnumerable<string> paths)
    {
        foreach (var path in paths)
        {
            foreach (var (identity, result) in _storageResults.ToArray())
            {
                if (!DeletionSafetyPolicy.IsWithin(path, result.Root)) continue;
                _storageResults.Remove(identity);
                _autoScanAttempts.Remove(result.Root);
            }
            foreach (var watch in _watches.Values)
                if (DeletionSafetyPolicy.IsWithin(path, watch.Root)) watch.Add(path, removed: true);
        }
        _folderFrame = null;
    }

    private async void RefreshIndex(object? sender, EventArgs e)
    {
        if (_closing || _scanning || _busy || _updatingIndex || _choosingStorage || _storageIdentity is null
            || !_watches.TryGetValue(_storageIdentity, out var watch) || watch.Index is not { } index) return;
        if (!_lostEvents && watch.Missed)
        {
            _lostEvents = true;
            BubbleStatus.Text += IndexStatus;
        }
        var changes = watch.Take(out var removed);
        if (changes.Length == 0) return;
        _updatingIndex = true;
        var token = watch.Token;
        var started = System.Diagnostics.Stopwatch.StartNew();
        try
        {
            var next = await Task.Run(() => index.Refresh(changes, token, removed), token);
            if (token.IsCancellationRequested || _closing) return;
            watch.Index = next;
            if (!ReferenceEquals(index, _folderIndex)) return;
            _folderIndex = next;
            _explorerCache.Invalidate(changes, removed);
            var path = _currentDirectory;
            if (path is null || _busy || _scanning || _choosingStorage || CurrentSection != Section.Explorer
                || !changes.Any(change => DeletionSafetyPolicy.IsWithin(change, path))) return;
            if (_browseCancellation is not null) { foreach (var change in changes) watch.Add(change); return; }
            var generation = _browseGeneration;
            var items = await ReadExplorerDirectory(path, next.Sizes, token);
            if (generation != _browseGeneration || !ReferenceEquals(next, _folderIndex) || token.IsCancellationRequested || _closing) return;
            if (_allExplorerItems.SequenceEqual(items)) return;
            var selected = ExplorerGrid.SelectedItems.OfType<ScanEntry>().Select(item => item.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
            var scroll = GridScroll(ExplorerGrid)?.VerticalOffset ?? 0;
            _allExplorerItems = items.ToList();
            ApplyExplorerFilter();
            foreach (var item in _explorer.Where(item => selected.Contains(item.Path))) ExplorerGrid.SelectedItems.Add(item);
            GridScroll(ExplorerGrid)?.ScrollToVerticalOffset(scroll);
            if (ExplorerShowsGraph) await LoadBubblesAsync(path);
        }
        catch (OperationCanceledException) { }
        catch (Exception error)
        {
            watch.Missed = true;
            Diagnostics.Write("actualisation-index", error);
        }
        finally
        {
            _updatingIndex = false;
            _indexTimer.Interval = TimeSpan.FromSeconds(Math.Clamp(started.Elapsed.TotalSeconds * 3, 4, 120));
        }
    }
}
