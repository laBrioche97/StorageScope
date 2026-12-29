using System.Windows;
using System.Windows.Controls;

namespace StorageScope.Windows;

public partial class MainWindow
{
    private bool _categoryList;
    private CategoryTile[] _categoryCards = [];

    private void PrepareCategoryCards(ScanResult? result)
    {
        var ordered = result?.Categories.Where(category => category.FileCount > 0 || category.Bytes > 0)
            .OrderByDescending(category => category.Bytes).ToArray() ?? [];
        UsageRing.Show(ordered);
        OverviewCategories.ItemsSource = ordered.Take(4);
        _categoryCards = result is null ? [] : ordered.Select(category => new CategoryTile(category,
            category.Bytes * 100d / Math.Max(1, result.IdentifiedBytes))
        {
            Samples = result.CategoryFiles.GetValueOrDefault(category.Category)?
                .OrderByDescending(item => item.Size).Take(3).ToArray() ?? []
        }).ToArray();
        if (result is null) _categoryList = false;
        RefreshStorageSummary();
    }

    private void RefreshStorageSummary()
    {
        var drive = DrivePicker.SelectedItem as DriveChoice;
        OverviewVolumeName.Text = drive?.VolumeLabel ?? "Choisir un disque";
        OverviewVolumeUsed.Text = DiskUsageLabel.Text;
        UnattributedSpace.Text = "";
        if (drive?.Capacity is long total && total > 0 && DiskUsage.Visibility == Visibility.Visible)
        {
            var used = (long)Math.Round(DiskUsage.Value * total);
            OverviewVolumeUsed.Text = $"{SizeFormatter.Format(used)} utilisés sur {SizeFormatter.Format(total)}";
            if (_result is not null)
                UnattributedSpace.Text = $"Système et espace non attribué · {SizeFormatter.Format(Math.Max(0, used - _result.IdentifiedBytes))}";
        }
        IdentifiedLabel.Text = _result?.AccessErrors > 0 ? "partiels" : "identifiés";
        OverviewMetrics.Visibility = _result is not null ? Visibility.Visible : Visibility.Collapsed;
        OverviewBreakdown.Visibility = _categoryCards.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdateOverviewLayout();
    }

    private void UpdateOverviewLayout()
    {
        var height = WorkspaceArea.ActualHeight;
        var condensed = _categoryCards.Length > 0 && height < 585;
        OverviewCard.Visibility = CurrentSection == Section.Overview && !_scanning && (_result is null || height >= 420)
            ? Visibility.Visible : Visibility.Collapsed;
        OverviewCapacity.Visibility = condensed ? Visibility.Collapsed : Visibility.Visible;
        OverviewCard.Padding = new Thickness(16, condensed ? 7 : 12, 16, condensed ? 7 : 9);
        OverviewCard.ToolTip = condensed ? $"{OverviewVolumeUsed.Text}\n{UnattributedSpace.Text}" : null;
    }

    private void UpdateCategoryPresentation()
    {
        var category = CurrentSection == Section.Categories;
        var overview = CurrentSection == Section.Overview;
        var gallery = category && !_categoryList;
        var scanNeeded = _result is null;
        var filters = !gallery && !(overview && scanNeeded);
        UpdateOverviewLayout();
        FilterStrip.Visibility = filters ? Visibility.Visible : Visibility.Collapsed;
        if (!filters) ExtraFilters.Visibility = Visibility.Collapsed;
        ViewCategories.Visibility = overview && !scanNeeded ? Visibility.Visible : Visibility.Collapsed;
        CategoryMode.Visibility = category && !scanNeeded ? Visibility.Visible : Visibility.Collapsed;
        CategoryMode.Content = _categoryList ? "Toutes les catégories" : "Tous les fichiers";
        CategoryDetails.Visibility = _categoryList ? Visibility.Visible : Visibility.Collapsed;
        CategoryGallery.Visibility = _categoryList ? Visibility.Collapsed : Visibility.Visible;
        if (overview || category) SearchPanel.Visibility = scanNeeded ? Visibility.Collapsed : Visibility.Visible;
        if (overview)
        {
            OverviewEmpty.Visibility = LargestFilesGrid.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            OverviewEmptyTitle.Text = _scanning ? "Analyse en cours…" : scanNeeded ? "Repérez les fichiers volumineux" : "Aucun fichier à afficher";
            OverviewEmptyDetail.Text = _scanning ? "Les tailles et les catégories seront disponibles à la fin de l’analyse." :
                scanNeeded ? "L’analyse mesure l’espace occupé par vos fichiers sur ce disque. Elle reste sur cet appareil." :
                "Essayez une autre recherche ou effacez les filtres.";
            OverviewScan.Visibility = scanNeeded && !_scanning ? Visibility.Visible : Visibility.Collapsed;
            OverviewScan.IsEnabled = !_busy && DrivePicker.SelectedItem is DriveChoice;
        }
        if (!gallery) { CategoryEmpty.Visibility = Visibility.Collapsed; return; }
        var query = ListSearch.Text.Trim();
        var cards = query.Length == 0 ? _categoryCards : _categoryCards.Where(card =>
            card.Name.Contains(query, StringComparison.CurrentCultureIgnoreCase)
            || _result?.CategoryFiles.GetValueOrDefault(card.Result.Category)?
                .Any(file => file.Name.Contains(query, StringComparison.CurrentCultureIgnoreCase)) == true).ToArray();
        CategoryCards.ItemsSource = cards;
        UnattributedCard.Visibility = cards.Length > 0 && query.Length == 0 && UnattributedSpace.Text.Length > 0
            ? Visibility.Visible : Visibility.Collapsed;
        CategoryEmpty.Visibility = cards.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        CategoryEmptyTitle.Text = _scanning ? "Classification des fichiers…" : scanNeeded ? "Analyse des catégories requise" : "Aucune catégorie trouvée";
        CategoryEmptyDetail.Text = _scanning ? "Les catégories apparaîtront à la fin de l’analyse." :
            scanNeeded ? "Lancez une analyse pour mesurer tous les fichiers accessibles." : "Essayez un autre nom de catégorie ou de fichier.";
        CategoryScan.Visibility = scanNeeded && !_scanning ? Visibility.Visible : Visibility.Collapsed;
        CategoryScan.IsEnabled = !_busy && DrivePicker.SelectedItem is DriveChoice;
    }

    private void CategoryMode_Click(object sender, RoutedEventArgs e)
    {
        _categoryList = !_categoryList;
        _compactFiltersOpen = false;
        ResetFilters_Click(this, new());
    }

    private void ViewCategories_Click(object sender, RoutedEventArgs e)
    {
        _categoryList = false;
        MainTabs.SelectedItem = CategoriesTab;
        ResetFilters_Click(this, new());
    }
}
