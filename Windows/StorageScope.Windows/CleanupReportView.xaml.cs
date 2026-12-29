using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;

namespace StorageScope.Windows;

public partial class CleanupReportView : UserControl
{
    internal event Action? SelectionChanged;
    internal event Action<string>? Reveal;
    internal event Action<string>? Explore;
    internal IReadOnlyList<FindingRow> Rows { get; private set; } = [];
    internal int VisibleCount { get; private set; }
    internal IEnumerable<GuidedFinding> Selection => Rows.Where(row => row.Selected).Select(row => row.Item);
    internal bool HasReport => Visibility == Visibility.Visible;

    public CleanupReportView() => InitializeComponent();

    internal void Present(StorageMap map, IReadOnlyList<GuidedFinding> findings)
    {
        MapSummary.Text = (map.Capacity > 0
            ? $"{SizeFormatter.Format(map.Used)} occupés sur {SizeFormatter.Format(map.Capacity)}. "
            : "Capacité indisponible. ") + "Cliquez sur une ligne pour voir ses plus gros dossiers.";
        if (map.Capacity > 0 && map.Entries.Sum(entry => (double)entry.Bytes) > map.Used)
            MapSummary.Text += " Les tailles logiques peuvent dépasser l’espace occupé.";
        MapRows.ItemsSource = map.Entries.Select(entry => new MapRow(entry, map.Used)).ToArray();
        Rows = findings.Select(item => new FindingRow(item, () => SelectionChanged?.Invoke())).ToArray();
        Visibility = Visibility.Visible;
        SelectionChanged?.Invoke();
    }

    internal void Reset()
    {
        Visibility = Visibility.Collapsed;
        MapRows.ItemsSource = Groups.ItemsSource = null;
        Rows = [];
        VisibleCount = 0;
    }

    internal void RemoveMoved(IReadOnlySet<string> moved)
    {
        if (moved.Count == 0) return;
        Rows = Rows.Where(row => !moved.Any(path => DeletionSafetyPolicy.IsWithin(row.Item.Path, path) ||
            DeletionSafetyPolicy.IsWithin(path, row.Item.Path))).ToArray();
        MapSummary.Text = "Carte de la dernière analyse. Relancez l’analyse du disque pour actualiser les tailles.";
    }

    internal void ApplyFilter(DisplayFilter filter, ResultOrder order)
    {
        if (!HasReport) return;
        var matching = Rows.Where(row => filter.Matches(row.Item.Title, row.Item.Path, row.Item.Size,
            row.Item.IsDirectory, CategoryClassifier.Classify(row.Item.Path))).ToArray();
        VisibleCount = matching.Length;
        var ordered = order switch
        {
            ResultOrder.Name => matching.OrderBy(row => row.Item.Title, StringComparer.CurrentCultureIgnoreCase),
            ResultOrder.Smallest => matching.OrderBy(row => row.Item.Size),
            _ => matching.OrderByDescending(row => row.Item.Size)
        };
        Groups.ItemsSource = ordered.GroupBy(row => row.Item.Kind)
            .Select(group => new FindingGroup(group.ToArray())).OrderByDescending(group => group.Total).ToArray();
        var bytes = GuidedCleanupAnalyzer.Bytes(Rows.Where(row => row.Item.CanSelect).Select(row => row.Item));
        FindingSummary.Text = Rows.Count == 0 ? "Aucun gros élément à trier en dehors des caches ci-dessous."
            : matching.Length == 0 ? "Aucun élément ne correspond aux filtres."
            : $"Jusqu’à {SizeFormatter.Format(bytes)} sur l’ensemble des suggestions. Rien n’est coché d’avance. Ouvrez « Détails » pour connaître les conséquences.";
    }

    private void ToggleMap_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { DataContext: MapRow current }) return;
        foreach (var row in MapRows.Items.OfType<MapRow>())
        {
            row.Expanded = row == current && !row.Expanded;
            row.Refresh();
        }
    }

    private void Details_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: FindingRow row }) { row.Expanded = !row.Expanded; row.Refresh(); }
    }

    private void More_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: FindingGroup group }) group.ShowAll();
    }

    private void Reveal_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string path }) Reveal?.Invoke(path);
    }

    private void Explore_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: FindingRow row }) Explore?.Invoke(row.Item.Path);
    }

    internal abstract class Row : INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler? PropertyChanged;
        public bool Expanded { get; set; }
        internal void Refresh() => PropertyChanged?.Invoke(this, new(null));
    }

    internal sealed class MapRow(StorageMapEntry entry, long used) : Row
    {
        public StorageMapEntry Entry => entry;
        public string Size => SizeFormatter.Format(entry.Bytes);
        public bool CanOpen => entry.Parts.Count != 0;
        public double Share => used > 0 ? Math.Min(1, (double)entry.Bytes / used) : 0;
        public string Description => $"{entry.Title}, {Size}, {Share:P0} de l’espace occupé";
        public string Chevron => Expanded ? "\uE70D" : "\uE76C";
        public object[] Parts { get; } = entry.Parts.Select(part =>
            new { part.Path, part.Note, DisplaySize = SizeFormatter.Format(part.Bytes) }).ToArray();
    }

    internal sealed class FindingRow(GuidedFinding item, Action changed) : Row
    {
        private bool _selected;
        public GuidedFinding Item => item;
        public bool Selected
        {
            get => _selected;
            set
            {
                if (_selected == value || value && !item.CanSelect) return;
                _selected = value;
                Refresh();
                changed();
            }
        }
        public string DetailsLabel => Expanded ? "Masquer" : "Détails";
        public GuidedCheck? Highlight => item.Checks.MaxBy(check => check.Level);
        public bool ShowHighlight => !Expanded && Highlight is not null;
    }

    private sealed class FindingGroup : Row
    {
        private readonly FindingRow[] _all;
        public string Title => _all[0].Item.Group;
        public string Explanation => _all[0].Item.Explanation;
        public long Total { get; }
        public string Amount { get; }
        public bool HasMore => !Expanded && _all.Length > 6;
        public string MoreLabel => $"Afficher les {_all.Length - 6} autres";
        public IEnumerable<FindingRow> Shown => Expanded ? _all : _all.Take(6);
        public FindingGroup(FindingRow[] items)
        {
            _all = items;
            Total = GuidedCleanupAnalyzer.Bytes(items.Select(row => row.Item));
            var selectable = GuidedCleanupAnalyzer.Bytes(items.Where(row => row.Item.CanSelect).Select(row => row.Item));
            Amount = selectable > 0 ? SizeFormatter.Format(selectable) : "À garder";
        }
        public void ShowAll() { Expanded = true; Refresh(); }
    }
}
