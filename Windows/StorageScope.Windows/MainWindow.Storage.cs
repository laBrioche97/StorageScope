using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Threading;

namespace StorageScope.Windows;

public partial class MainWindow
{
    private bool _refreshingDrives;
    private bool _choosingStorage;
    private int _storageGeneration;
    private int _volumeGeneration;
    private int _driveRefreshGeneration;
    private string? _storageIdentity;
    private readonly Dictionary<string, ScanResult> _storageResults = [];
    private DispatcherTimer? _deviceRefresh;
    private HwndSource? _deviceSource;
    internal Func<IReadOnlyList<DriveChoice>> StorageReader { get; set; } = () => DriveChoice.Mounted();

    private void ObserveStorageChanges()
    {
        _deviceSource = HwndSource.FromHwnd(new WindowInteropHelper(this).Handle);
        _deviceSource?.AddHook(StorageMessage);
        _deviceRefresh = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(700) };
        _deviceRefresh.Tick += async (_, _) => { _deviceRefresh.Stop(); await RefreshDrivesAsync(); };
        _indexTimer.Tick += RefreshIndex;
        _indexTimer.Start();
        Closed += (_, _) =>
        {
            _deviceRefresh.Stop();
            _deviceSource?.RemoveHook(StorageMessage);
            _indexTimer.Stop();
            _restoreIndex?.Cancel();
            foreach (var watch in _watches.Values) watch.Dispose();
            _watches.Clear();
        };
    }
    private IntPtr StorageMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (message == 0x0219 && _deviceRefresh is not null) { _deviceRefresh.Stop(); _deviceRefresh.Start(); }
        return IntPtr.Zero;
    }

    private async Task RefreshDrivesAsync()
    {
        var generation = ++_driveRefreshGeneration;
        IReadOnlyList<DriveChoice> drives;
        try { drives = await Task.Run(StorageReader); }
        catch (Exception error) { Diagnostics.Write("stockages", error); drives = []; }
        if (_closing || generation != _driveRefreshGeneration) return;
        var previous = DrivePicker.SelectedItem as DriveChoice;
        _refreshingDrives = true;
        try
        {
            DrivePicker.ItemsSource = drives;
            DrivePicker.SelectedItem = drives.FirstOrDefault(drive => drive.Identity == previous?.Identity) ?? drives.FirstOrDefault();
            StorageChoices.ItemsSource = drives;
        }
        finally { _refreshingDrives = false; }
        foreach (var (identity, watch) in _watches.ToArray())
            if (!drives.Any(item => item.Identity == identity && item.Root == watch.Root))
            {
                watch.Dispose();
                _watches.Remove(identity);
                _autoScanAttempts.Remove(watch.Root);
            }
        foreach (var (identity, result) in _storageResults.ToArray())
            if (!drives.Any(item => item.Identity == identity && item.Root == result.Root))
            {
                _storageResults.Remove(identity);
                _autoScanAttempts.Remove(result.Root);
            }
        if (_storageIdentity is not null && !drives.Any(drive => drive.Identity == _storageIdentity && drive.Root == previous?.Root))
        {
            if (previous is not null) _autoScanAttempts.Remove(previous.Root);
            _storageIdentity = null;
            InvalidateStorageReads(); ClearResults();
            ShowStorageChooser("Le stockage actif a été déconnecté. Choisissez un autre stockage.");
        }
        UpdateVolumeHeader();
    }

    private void InvalidateStorageReads(bool cancelScan = true)
    {
        ++_storageGeneration;
        _restoreIndex?.Cancel();
        if (cancelScan)
        {
            ++_volumeGeneration;
            _scanCancellation?.Cancel();
            _restoredNavigation = _lostEvents = false;
            _savedNavigation = null;
        }
        _browseCancellation?.Cancel(); _bubbleCancellation?.Cancel();
        ++_browseGeneration; ++_bubbleGeneration;
        SetNavigationPending(false); SetExplorerLoading(false);
    }
    private void ShowStorageChooser(string message)
    {
        _choosingStorage = true;
        _browseCancellation?.Cancel(); _bubbleCancellation?.Cancel(); ++_browseGeneration; ++_bubbleGeneration;
        SetNavigationPending(false); SetExplorerLoading(false);
        StorageChooserMessage.Text = message;
        StorageChooser.Visibility = Visibility.Visible;
        StorageChoices.ItemsSource = DrivePicker.ItemsSource;
        UpdateResponsiveColumns();
        RefreshSectionHeading();
    }
    private async Task EnterExplorerAsync()
    {
        var generation = ++_storageGeneration;
        await RefreshDrivesAsync();
        if (_closing || generation != _storageGeneration || CurrentSection != Section.Explorer) return;
        var drives = DrivePicker.Items.OfType<DriveChoice>().ToArray();
        if (drives.Length == 1) await OpenStorageRootAsync(drives[0]);
        else ShowStorageChooser(drives.Length == 0 ? "Aucun stockage local accessible. Branchez un disque puis actualisez." : "Choisissez le stockage à explorer. Il s’ouvrira à sa racine.");
    }
    private async void ChangeStorage_Click(object sender, RoutedEventArgs e)
    {
        if (_busy) { ScanStatusText.Text = "Terminez l’opération en cours avant de changer de stockage."; return; }
        ShowStorageChooser("Recherche des stockages locaux…");
        await RefreshDrivesAsync();
        if (_choosingStorage && DrivePicker.Items.Count > 0) StorageChooserMessage.Text = "Choisissez un stockage pour ouvrir sa racine.";
        else if (_choosingStorage) StorageChooserMessage.Text = "Aucun stockage local accessible. Branchez un disque puis actualisez.";
        RefreshSectionHeading();
    }
    private async void StorageChoice_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as Button)?.DataContext is DriveChoice drive) await OpenStorageRootAsync(drive);
    }
    private async Task OpenStorageRootAsync(DriveChoice drive)
    {
        if (_busy) { ScanStatusText.Text = "Terminez l’opération en cours avant de changer de stockage."; return; }
        if (!DrivePicker.Items.OfType<DriveChoice>().Any(item => item.Identity == drive.Identity)) return;
        var previousIdentity = _storageIdentity;
        InvalidateStorageReads(cancelScan: previousIdentity != drive.Identity);
        var generation = _storageGeneration;
        _storageIdentity = drive.Identity;
        _refreshingDrives = true;
        try { DrivePicker.SelectedItem = drive; } finally { _refreshingDrives = false; }
        _choosingStorage = false; StorageChooser.Visibility = Visibility.Collapsed;
        UpdateResponsiveColumns();
        _browseHistory.Clear(); _historyPosition = -1;
        ResetExplorerScope();
        _sectionFilters[Section.Explorer] = new();
        if (CurrentSection == Section.Explorer) ResetFilters_Click(this, new());
        if (previousIdentity != drive.Identity) ClearResults();
        if (_result is null && !_scanning && _storageResults.TryGetValue(drive.Identity, out var cached) && cached.Root == drive.Root)
        {
            _watches.TryGetValue(drive.Identity, out var watch);
            var index = watch?.Index ?? await Task.Run(() => new FolderIndex(cached));
            if (generation != _storageGeneration || _closing || _scanning) return;
            _folderIndex = index;
            _result = cached;
            _lostEvents = watch is null || watch.Missed;
            PopulateResult(cached);
        }
        else if (_folderIndex is null && _result is null) await RestoreNavigationAsync(drive, generation);
        if (_closing || generation != _storageGeneration) return;
        UpdateVolumeHeader();
        if (!_scanning) ScanStatusText.Text = "";
        await BrowseAsync(drive.Root);
        if (generation == _storageGeneration && !_choosingStorage) EnsureBubbleAnalysis();
        if (generation == _storageGeneration) EnsureGuidedAnalysis();
    }
}

public sealed class DriveChoice
{
    private readonly DriveInfo? _drive;
    public string Root { get; }
    public string Identity { get; }
    public string VolumeLabel { get; }
    public long? Capacity { get; }
    public long? Free { get; }
    public long AvailableBytes => _drive?.AvailableFreeSpace ?? Free ?? throw new IOException("Espace libre indisponible.");
    public string FreeLabel => Free is long bytes ? $"{SizeFormatter.Format(bytes)} libres" : "Espace libre indisponible";
    public string CapacityLabel => Capacity is long bytes ? $"Capacité : {SizeFormatter.Format(bytes)}" : "Capacité indisponible";
    public bool HasStatistics => Capacity > 0 && Free.HasValue;
    public double UsedFraction => HasStatistics ? Math.Clamp(1 - (double)Free!.Value / Capacity!.Value, 0, 1) : 0;
    public string SpaceDescription => HasStatistics ? $"{FreeLabel} sur {SizeFormatter.Format(Capacity!.Value)}" : $"{FreeLabel} · {CapacityLabel}";
    public DriveChoice(DriveInfo drive)
    {
        _drive = drive; Root = drive.RootDirectory.FullName;
        var name = new StringBuilder(1024);
        Identity = GetVolumeNameForVolumeMountPoint(Root, name, name.Capacity) ? name.ToString() : Root;
        try { VolumeLabel = string.IsNullOrWhiteSpace(drive.VolumeLabel) ? $"Disque local ({Root.TrimEnd('\\')})" : $"{drive.VolumeLabel} ({Root.TrimEnd('\\')})"; }
        catch (IOException) { VolumeLabel = Root; }
        try { Capacity = drive.TotalSize; Free = drive.AvailableFreeSpace; } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
    internal DriveChoice(string root, string identity, string name, long? capacity, long? free)
    { Root = root; Identity = identity; VolumeLabel = name; Capacity = capacity; Free = free; }
    internal static IReadOnlyList<DriveChoice> Mounted()
    {
        var drives = new List<DriveChoice>();
        foreach (var drive in DriveInfo.GetDrives())
            try { if (drive.IsReady && drive.DriveType is DriveType.Fixed or DriveType.Removable) drives.Add(new(drive)); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Diagnostics.Write("stockage-inaccessible", error); }
        return drives;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetVolumeNameForVolumeMountPointW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetVolumeNameForVolumeMountPoint(string root, StringBuilder name, int length);
}
