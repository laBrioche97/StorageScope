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
        var compact = ActualWidth < 950;
        var offer = _availableUpdate is not null && !_checkingUpdate && !_installingUpdate;
        VersionText.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        UpdateStatusButton.ContentTemplate = compact && offer ? (DataTemplate)FindResource("UpdateIcon") : null;
        DrivePicker.Width = compact ? 148 : ActualWidth < 1100 ? 164 : 185;
        RecycleBinButton.ContentTemplate = (DataTemplate)FindResource(compact || (offer && ActualWidth < 1100) ? "RecycleIcon" : "RecycleLabel");
        CancelButton.Visibility = _busy || _scanning ? Visibility.Visible : Visibility.Collapsed;
        ScanButton.Visibility = _busy || _scanning ? Visibility.Collapsed : Visibility.Visible;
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
        RecalculateButton.IsEnabled = !_busy && !_scanning;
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
        var width = ActualWidth - NavigationColumn.Width.Value - 16;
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
        var content = new DockPanel { Margin = new Thickness(10) };
        var close = new Button { Content = "Fermer", IsCancel = true, HorizontalAlignment = HorizontalAlignment.Right };
        DockPanel.SetDock(close, Dock.Bottom);
        content.Children.Add(close);
        content.Children.Add(new ContentControl { Content = app, ContentTemplate = (DataTemplate)FindResource("ApplicationDetails") });
        var details = new Window
        {
            Title = app.Name, Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Width = 430, Height = Math.Min(540, ActualHeight - 22), MinHeight = 340, MinWidth = 350,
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
