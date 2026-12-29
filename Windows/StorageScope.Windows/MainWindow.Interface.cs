using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace StorageScope.Windows;

public partial class MainWindow
{
    private bool _navigationCollapsed;
    private string? _highlightedExplorerPath;
    private readonly List<string> _browseHistory = [];
    private int _historyPosition = -1;
    internal Func<string?>? DuplicateDirectoryPicker { get; set; }
    private void InitializeInterface()
    {
        Title = AppIdentity.Title;
        SectionNavigation.SelectedIndex = 0;
        RefreshSectionHeading();
    }
    private void SectionNavigation_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (!_viewsReady || SectionNavigation.SelectedItem is not ListBoxItem selected) return;
        MainTabs.SelectedItem = MainTabs.Items.OfType<TabItem>().FirstOrDefault(tab => Equals(tab.Tag, selected.Tag));
        CloseNavigationOverlay();
    }

    private bool _overlayOpen;
    private void ToggleNavigation_Click(object sender, RoutedEventArgs e)
    {
        if (WorkspaceRoot.ActualWidth < 950) _overlayOpen = !_overlayOpen;
        else _navigationCollapsed = !_navigationCollapsed;
        UpdateResponsiveColumns();
        if (_overlayOpen) ((ListBoxItem)SectionNavigation.SelectedItem)?.Focus();
    }
    private void DismissNavigation(object sender, System.Windows.Input.MouseButtonEventArgs e) => CloseNavigationOverlay();
    private void CloseNavigationOverlay()
    {
        if (!_overlayOpen) return;
        _overlayOpen = false;
        UpdateNavigationLayout();
        NavigationToggle.Focus();
    }
    private void UpdateNavigationLayout()
    {
        if (SectionNavigation is null) return;
        var compact = WorkspaceRoot.ActualWidth < 950;
        if (!compact) _overlayOpen = false;
        var pinned = !compact && !_navigationCollapsed;
        NavigationColumn.Width = new GridLength(pinned ? 217 : 0);
        NavigationPanel.Visibility = pinned || _overlayOpen ? Visibility.Visible : Visibility.Collapsed;
        NavigationBackdrop.Visibility = _overlayOpen ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RefreshSectionHeading()
    {
        if (SectionHeading is null) return;
        var choosing = CurrentSection == Section.Explorer && _choosingStorage;
        var apps = CurrentSection == Section.Applications;
        SectionHeading.Visibility = SectionSummary.Visibility = Visibility.Visible;
        SectionHeading.Text = choosing ? "Choisir un stockage" : (MainTabs.SelectedItem as TabItem)?.Header?.ToString() ?? "Applications et jeux";
        var count = CurrentSection switch
        {
            Section.Applications => ApplicationsGrid.Items.Count,
            Section.Overview => LargestFilesGrid.Items.Count,
            Section.Explorer => ExplorerGrid.Items.Count,
            Section.Categories => CategoryFilesGrid.Items.Count,
            _ => CleanupGrid.Items.Count + CleanupReport.VisibleCount
        };
        var drive = DrivePicker.SelectedItem as DriveChoice;
        var available = drive is null ? "" : drive.VolumeLabel + " · " + DiskUsageLabel.Text;
        var elements = count == 1 ? "1 élément" : $"{count:N0} éléments";
        SectionSummary.Text = CurrentSection switch
        {
            Section.Applications when count == 0 && _inventoryCancellation is not null => "Recherche des applications et jeux…",
            Section.Applications => count == 1 ? "1 application ou jeu" : $"{count:N0} applications et jeux",
            Section.Explorer when choosing => StorageChooserMessage.Text,
            Section.Explorer when _navigationPending => "Ouverture du dossier…",
            Section.Explorer when _explorerNavigationError is not null => "Impossible d’ouvrir le dossier.",
            Section.Explorer when count == 0 && _currentDirectory is null => "Ouvrez un dossier pour comparer les tailles.",
            Section.Explorer => elements + (_scanning ? " · Analyse en cours" : ""),
            Section.Categories when _result is not null => $"{SizeFormatter.Format(_result.IdentifiedBytes)} identifiés · " + (_result.AccessErrors > 0 ? "Analyse partielle" : "Analyse complète"),
            Section.Overview or Section.Cleanup when available.Length > 0 => available,
            _ => _result is null ? "Analysez le disque pour afficher les résultats." : elements
        };
        SearchPrompt.Text = CurrentSection switch
        {
            Section.Applications => "Rechercher une application",
            Section.Explorer => "Rechercher un fichier",
            Section.Categories => "Rechercher une catégorie",
            _ => "Rechercher un élément"
        };
        var loading = _inventoryCancellation is not null && _applications.Count == 0;
        EmptyInventory.Visibility = apps && count == 0 ? Visibility.Visible : Visibility.Collapsed;
        EmptyInventoryTitle.Text = loading ? "Recherche des applications…" : "Aucune application à afficher";
        EmptyInventoryHint.Text = loading ? "L’inventaire reste disponible hors ligne." :
            _applications.Count == 0 ? "Actualisez l’inventaire de cet ordinateur." : "Essayez une autre recherche ou effacez les filtres.";
        RefreshApplicationsButton.Visibility = apps ? Visibility.Visible : Visibility.Collapsed;
        ChangeStorageButton.Visibility = CurrentSection == Section.Explorer && !choosing ? Visibility.Visible : Visibility.Collapsed;
        UpdateEmptyExplorer();
        SearchPanel.Visibility = choosing ? Visibility.Collapsed : Visibility.Visible;
        if (CurrentSection == Section.Categories && _categoryList) SearchPrompt.Text = "Rechercher un fichier";
        UpdateCategoryPresentation();
        RefreshCleanupPresentation();
        if (apps && count > 0 && ApplicationsGrid.SelectedItem is null) ApplicationsGrid.SelectedIndex = 0;
        foreach (var item in SectionNavigation.Items.OfType<ListBoxItem>())
            if (Equals(item.Tag, (MainTabs.SelectedItem as TabItem)?.Tag)) SectionNavigation.SelectedItem = item;
    }
    private void OverviewCategory_Click(object sender, RoutedEventArgs e)
    {
        var category = (sender as Button)?.DataContext switch
        {
            CategoryTile card => card.Result,
            CategoryResult result => result,
            _ => null
        };
        if (category is null) return;
        _categoryList = true;
        _compactFiltersOpen = false;
        MainTabs.SelectedItem = CategoriesTab;
        ResetFilters_Click(this, new());
        CategoryFilter.SelectedItem = CategoryFilter.Items.OfType<CategoryChoice>().First(item => item.Category == category.Category);
    }
    private void SetExplorerLoading(bool loading, string message = "Lecture du dossier…")
    {
        ExplorerLoader.Message = message;
        _loadingDelay?.Stop();
        if (!loading) { ExplorerLoadingPanel.Visibility = Visibility.Collapsed; return; }
        _loadingDelay ??= new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
        _loadingDelay.Tick -= ShowDelayedLoader; _loadingDelay.Tick += ShowDelayedLoader; _loadingDelay.Start();
    }
    private void ShowDelayedLoader(object? sender, EventArgs e) { _loadingDelay?.Stop(); ExplorerLoadingPanel.Visibility = Visibility.Visible; }

    private void CancelExplorer_Click(object sender, RoutedEventArgs e)
    {
        _browseCancellation?.Cancel(); _bubbleCancellation?.Cancel(); _scanCancellation?.Cancel();
        ++_browseGeneration; ++_bubbleGeneration;
        SetNavigationPending(false); SetExplorerLoading(false); BubbleStatus.Text = "Chargement annulé. Cliquez sur Analyser le disque ou ouvrez un dossier pour reprendre.";
    }
    private async void ExplorerBack_Click(object sender, RoutedEventArgs e) => await BrowseHistoryAsync(-1);
    private async void ExplorerForward_Click(object sender, RoutedEventArgs e) => await BrowseHistoryAsync(1);
    private async Task BrowseHistoryAsync(int direction)
    {
        if (_navigationPending && direction < 0) { CancelExplorer_Click(this, new()); return; }
        var position = _historyPosition + direction;
        if (position < 0 || position >= _browseHistory.Count) return;
        _navigationBack = direction < 0; _historyPosition = position; await BrowseAsync(_browseHistory[position], false);
    }
    private void RecordBrowse(string path)
    {
        if (_historyPosition >= 0 && string.Equals(_browseHistory[_historyPosition], path, StringComparison.OrdinalIgnoreCase)) return;
        _browseHistory.RemoveRange(_historyPosition + 1, _browseHistory.Count - _historyPosition - 1);
        _browseHistory.Add(path); _historyPosition = _browseHistory.Count - 1;
    }
    private void ExplorerSelection_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (ExplorerGrid.SelectedItem is not ScanEntry entry) return;
        HighlightExplorer(entry.Path);
        BubbleStatus.Text = $"{entry.Name} · {entry.DisplaySize}\n{entry.Path}" + (entry.IsDirectory ? "\nCliquez sur sa bulle ou double-cliquez pour ouvrir ce dossier." : "\nClic droit : ouvrir, afficher l’emplacement ou mettre à la corbeille.");
    }
    private void HighlightExplorer(string? path)
    {
        var old = _allExplorerItems.FirstOrDefault(item => item.Path == _highlightedExplorerPath);
        if (old is not null && ExplorerGrid.ItemContainerGenerator.ContainerFromItem(old) is DataGridRow previous) previous.ClearValue(Control.BackgroundProperty);
        _highlightedExplorerPath = path;
        var highlighted = _allExplorerItems.FirstOrDefault(item => item.Path == path);
        if (highlighted is not null && ExplorerGrid.ItemContainerGenerator.ContainerFromItem(highlighted) is DataGridRow row) row.SetResourceReference(Control.BackgroundProperty, "SelectionBrush");
        foreach (var button in BubbleCanvas.Children.OfType<BubbleButton>())
        {
            button.Highlighted = button.Circle.Path == path || !string.IsNullOrWhiteSpace(ListSearch.Text) && button.Circle.Name.Contains(ListSearch.Text, StringComparison.CurrentCultureIgnoreCase);
            button.InvalidateVisual();
        }
    }
    private void ExplorerRow_Loading(object sender, DataGridRowEventArgs e)
    {
        // A virtualized row may have been used for a different bubble before scrolling.
        if (e.Row.Item is ScanEntry entry && entry.Path == _highlightedExplorerPath)
            e.Row.SetResourceReference(Control.BackgroundProperty, "SelectionBrush");
        else e.Row.ClearValue(Control.BackgroundProperty);
        e.Row.MouseEnter -= ExplorerRow_MouseEnter; e.Row.MouseEnter += ExplorerRow_MouseEnter;
        e.Row.MouseLeave -= ExplorerRow_MouseLeave; e.Row.MouseLeave += ExplorerRow_MouseLeave;
    }
    private void ExplorerRow_MouseEnter(object sender, System.Windows.Input.MouseEventArgs e) { if ((sender as DataGridRow)?.Item is ScanEntry entry) HighlightExplorer(entry.Path); }
    private void ExplorerRow_MouseLeave(object sender, System.Windows.Input.MouseEventArgs e) => HighlightExplorer((ExplorerGrid.SelectedItem as ScanEntry)?.Path);
    private void UpdateEmptyExplorer()
    {
        var empty = CurrentSection == Section.Explorer && !_choosingStorage && !_navigationPending
            && _currentDirectory is not null && ExplorerGrid.Items.Count == 0;
        EmptyExplorer.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
        if (!empty) return;
        var folderEmpty = _allExplorerItems.Count == 0 || _explorerNavigationError is not null;
        Grid.SetColumnSpan(EmptyExplorer, folderEmpty ? 2 : 1);
        Grid.SetRow(EmptyExplorer, folderEmpty ? 0 : Grid.GetRow(ExplorerGrid));
        Grid.SetRowSpan(EmptyExplorer, folderEmpty ? 2 : 1);
        EmptyExplorerText.Text = _explorerNavigationError ?? (folderEmpty
            ? "Ce dossier est vide." : "Aucun élément ne correspond aux filtres.");
    }

    private void LayoutExplorer()
    {
        if (ExplorerSplit is null) return;
        var showGraph = ExplorerShowsGraph;
        var stacked = ExplorerSplit.ActualWidth is > 0 and < 540 && showGraph;
        void Mode(Button button, bool selected)
        {
            if (selected) button.SetResourceReference(BackgroundProperty, "PanelBrush");
            else button.Background = Brushes.Transparent;
            button.FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal;
        }
        Mode(ExplorerCombinedButton, _bubbleMode);
        Mode(ExplorerListButton, !_bubbleMode);
        DirectFilesButton.Visibility = CurrentSection == Section.Explorer && !_choosingStorage && showGraph ? Visibility.Visible : Visibility.Collapsed;
        BubbleLegend.Visibility = showGraph ? Visibility.Visible : Visibility.Collapsed;
        RefreshHistoryControls();
        System.Windows.Automation.AutomationProperties.SetItemStatus(ExplorerCombinedButton, _bubbleMode ? "Mode préféré sélectionné" : "Non sélectionné");
        System.Windows.Automation.AutomationProperties.SetItemStatus(ExplorerListButton, !_bubbleMode ? "Mode préféré sélectionné" : "Non sélectionné");
        ExplorerGrid.Columns[2].Visibility = showGraph ? Visibility.Collapsed : Visibility.Visible;
        ExplorerGrid.Columns[3].Visibility = !showGraph && WorkspaceRoot.ActualWidth >= 1000 ? Visibility.Visible : Visibility.Collapsed;
        ExplorerGrid.Columns[4].Visibility = !showGraph && WorkspaceRoot.ActualWidth >= 1100 ? Visibility.Visible : Visibility.Collapsed;
        ExplorerSplit.ColumnDefinitions[1].Width = new GridLength(showGraph && !stacked ? 1 : 0, GridUnitType.Star);
        ExplorerSplit.RowDefinitions[0].Height = new GridLength(1, GridUnitType.Star);
        ExplorerSplit.RowDefinitions[1].Height = new GridLength(stacked ? 1 : 0, GridUnitType.Star);
        Grid.SetColumn(BubblePanel, stacked ? 0 : 1); Grid.SetRow(BubblePanel, 0);
        Grid.SetColumn(ExplorerGrid, 0); Grid.SetRow(ExplorerGrid, stacked ? 1 : 0);
        UpdateEmptyExplorer();
        BubblePanel.Visibility = showGraph ? Visibility.Visible : Visibility.Collapsed;
        ExplorerGrid.Visibility = Visibility.Visible;
        BubblePanel.Margin = new Thickness(stacked ? 0 : 10, 0, 0, 0);
        Grid.SetColumn(ExplorerLoadingPanel, stacked || !showGraph ? 0 : 1);
        Grid.SetColumnSpan(ExplorerLoadingPanel, 1); Grid.SetRowSpan(ExplorerLoadingPanel, 1);
    }
}
