using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace StorageScope.Windows;

public partial class MainWindow
{
    private void WorkspaceKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            if (_overlayOpen) { CloseNavigationOverlay(); e.Handled = true; }
            else if (ListSearch.IsKeyboardFocusWithin && ListSearch.Text.Length > 0) { ListSearch.Clear(); e.Handled = true; }
            return;
        }
        if (e.Key == Key.L && Keyboard.Modifiers == ModifierKeys.Control && ExplorerNavigationBar.IsVisible)
        {
            CloseNavigationOverlay();
            EditExplorerPath_Click(this, new());
            e.Handled = true;
        }
        if (e.Key == Key.F && Keyboard.Modifiers == ModifierKeys.Control && SearchPanel.IsVisible)
        {
            CloseNavigationOverlay();
            ListSearch.Focus();
            ListSearch.SelectAll();
            e.Handled = true;
        }
    }

    private void UpdateCommandBar()
    {
        var compact = WorkspaceRoot.ActualWidth < 950;
        var offer = _availableUpdate is not null && !_checkingUpdate && !_installingUpdate;
        VersionText.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        UpdateStatusButton.ContentTemplate = compact && offer ? (DataTemplate)FindResource("UpdateIcon") : null;
        DrivePicker.Width = compact ? 148 : WorkspaceRoot.ActualWidth < 1100 ? 164 : 185;
        RecycleBinButton.ContentTemplate = (DataTemplate)FindResource(compact || (offer && WorkspaceRoot.ActualWidth < 1100) ? "RecycleIcon" : "RecycleLabel");
        CancelButton.Visibility = _busy || _scanning ? Visibility.Visible : Visibility.Collapsed;
        ScanButton.Visibility = _busy || _scanning ? Visibility.Collapsed : Visibility.Visible;
        ScanButton.IsEnabled = !_busy && !_scanning && DrivePicker.SelectedItem is DriveChoice;
        ScanProgressBar.Visibility = _scanning ? Visibility.Visible : Visibility.Collapsed;
        RefreshApplicationsButton.IsEnabled = !_busy && !_scanning;
    }

    private void RefreshCleanupPresentation()
    {
        if (CleanupStart is null) return;
        var active = CurrentSection == Section.Cleanup;
        var report = CleanupReport.HasReport;
        var welcome = active && !report && _result is null && !_scanning && !_busy
            && _cleanup.Count == 0 && CleanupActionStatus.Text.Length == 0 && GuidedResult.Visibility != Visibility.Visible;
        CleanupWelcome.Visibility = welcome ? Visibility.Visible : Visibility.Collapsed;
        CleanupScroll.Visibility = welcome ? Visibility.Collapsed : Visibility.Visible;
        CleanupFooter.Visibility = welcome ? Visibility.Collapsed : Visibility.Visible;
        CleanupStart.Visibility = report ? Visibility.Collapsed : Visibility.Visible;
        RecalculateButton.Visibility = active && report ? Visibility.Visible : Visibility.Collapsed;
        WelcomeCalculateButton.IsEnabled = CalculateCleanupButton.IsEnabled = RecalculateButton.IsEnabled =
            !_busy && !_scanning && DrivePicker.SelectedItem is DriveChoice;
        CleanupCandidatesPanel.Visibility = _cleanup.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (!active) return;
        FilterStrip.Visibility = SearchPanel.Visibility = welcome ? Visibility.Collapsed : Visibility.Visible;
        if (welcome) ExtraFilters.Visibility = Visibility.Collapsed;
        SectionHeading.Visibility = SectionSummary.Visibility = welcome ? Visibility.Collapsed : Visibility.Visible;
    }

    private void RefreshHistoryControls()
    {
        NavBack.IsEnabled = _navigationPending || _historyPosition > 0;
        NavForward.IsEnabled = !_navigationPending && _historyPosition >= 0 && _historyPosition + 1 < _browseHistory.Count;
        NavParent.IsEnabled = _currentDirectory is not null && _currentDirectory != (DrivePicker.SelectedItem as DriveChoice)?.Root;
    }

    private async void RefreshExplorer_Click(object sender, RoutedEventArgs e)
    {
        if (_busy) return;
        if (_choosingStorage || _currentDirectory is null) { ChangeStorage_Click(sender, e); return; }
        try { await BrowseAsync(_currentDirectory, false); }
        catch (Exception error) { ShowError("Impossible d’actualiser le dossier.", error); }
    }

    private void ClearSearch_Click(object sender, RoutedEventArgs e)
    {
        ListSearch.Clear();
        ListSearch.Focus();
    }

    private void UpdateInventoryLayout()
    {
        if (InventoryInspector is null || AppDetailsButton is null) return;
        var selected = ApplicationsGrid.SelectedItem is InstalledApplication;
        var width = WorkspaceRoot.ActualWidth - NavigationColumn.Width.Value;
        var inspect = width >= 838;
        InventoryInspector.Width = Math.Clamp(width * .285, 246, 290);
        InventoryInspector.Visibility = selected && inspect ? Visibility.Visible : Visibility.Collapsed;
        AppDetailsButton.Visibility = inspect ? Visibility.Collapsed : Visibility.Visible;
        AppDetailsButton.IsEnabled = selected;
        UninstallButton.IsEnabled = selected && !_scanning && !_busy;
    }

    private void AppDetails_Click(object sender, RoutedEventArgs e)
    {
        if (ApplicationsGrid.SelectedItem is not InstalledApplication app) return;
        ShowDetails(app.Name, app, "ApplicationDetails");
    }

    private void UpdateFileLayout()
    {
        if (FileSelectionBar is null) return;
        var count = LargestFilesGrid.SelectedItems.Count;
        var width = WorkspaceRoot.ActualWidth - NavigationColumn.Width.Value;
        var inspect = count == 1 && width >= 838 && WorkspaceArea.ActualHeight >= 585;
        FileInspector.Visibility = inspect ? Visibility.Visible : Visibility.Collapsed;
        FileSelectionBar.Visibility = count > 0 ? Visibility.Visible : Visibility.Collapsed;
        FileDetailsButton.Visibility = count == 1 && !inspect ? Visibility.Visible : Visibility.Collapsed;
        ReviewFilesButton.IsEnabled = count > 0 && !_busy && !_scanning && DrivePicker.SelectedItem is DriveChoice
            && !LargestFilesGrid.SelectedItems.OfType<ScanEntry>().Any(item => item.IsOnlineOnly);
        var available = width - 44 - (inspect ? FileInspector.Width : 0);
        LargestFilesGrid.Columns[3].Visibility = available >= 612 ? Visibility.Visible : Visibility.Collapsed;
        LargestFilesGrid.Columns[4].Visibility = available >= 780 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OverviewSelection_Changed(object sender, SelectionChangedEventArgs e)
    {
        UpdateFileLayout();
        var selection = LargestFilesGrid.SelectedItems.OfType<ScanEntry>().ToArray();
        var count = selection.Length == 1 ? "1 élément sélectionné" : $"{selection.Length:N0} éléments sélectionnés";
        var size = selection.Any(item => !item.HasKnownSize || item.IsOnlineOnly)
            ? "Taille incomplète" : SizeFormatter.Format(selection.Sum(item => item.Size));
        FileSelectionSummary.Text = $"{count} · {size}";
    }

    private void FileDetails_Click(object sender, RoutedEventArgs e)
    {
        if (LargestFilesGrid.SelectedItem is ScanEntry file) ShowDetails(file.Name, file, "FileDetails");
    }

    private void RevealFile_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: ScanEntry { IsOnlineOnly: false } file }) SafeReveal(file.Path);
    }

    private void CopyFilePath_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { DataContext: ScanEntry file }) return;
        try { Clipboard.SetText(file.Path); }
        catch (Exception error) { ShowError("Impossible de copier le chemin.", error); }
    }

    private async void ReviewFiles_Click(object sender, RoutedEventArgs e)
    {
        if (!ReviewFilesButton.IsEnabled || CurrentSection != Section.Overview) return;
        var files = LargestFilesGrid.SelectedItems.OfType<ScanEntry>().ToList();
        if (files.Count > 0 && !files.Any(file => file.IsOnlineOnly)) await TrashEntriesAsync(files);
    }

    private void ShowDetails(string title, object item, string template)
    {
        var content = new DockPanel { Margin = new Thickness(10) };
        var close = new Button { Content = "Fermer", IsCancel = true, HorizontalAlignment = HorizontalAlignment.Right };
        DockPanel.SetDock(close, Dock.Bottom);
        content.Children.Add(close);
        content.Children.Add(new ContentControl { Content = item, ContentTemplate = (DataTemplate)FindResource(template) });
        var details = new Window
        {
            Title = title, Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Width = 430, Height = Math.Min(540, WorkspaceRoot.ActualHeight - 22), MinHeight = 340, MinWidth = 350,
            Style = (Style)FindResource(typeof(Window)), Content = content
        };
        details.ShowDialog();
    }

    private void RevealApplication_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: InstalledApplication { HasInstallLocation: true } app })
            SafeReveal(app.InstallLocation!);
    }
}
