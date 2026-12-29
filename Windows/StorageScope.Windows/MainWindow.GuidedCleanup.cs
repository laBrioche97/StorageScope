using System.IO;
using System.Windows;
using System.Windows.Controls;

namespace StorageScope.Windows;

public partial class MainWindow
{
    private bool _openingFinding;
    private bool _calculatingCleanup;

    private void InitializeGuidedCleanup()
    {
        CleanupReport.SelectionChanged += UpdateCleanupSelection;
        CleanupReport.Reveal += SafeReveal;
        CleanupReport.Explore += async path =>
        {
            if (_busy || _scanning || _result is null || !DeletionSafetyPolicy.IsWithin(path, _result.Root)) return;
            _openingFinding = true;
            try
            {
                _choosingStorage = false;
                StorageChooser.Visibility = Visibility.Collapsed;
                MainTabs.SelectedItem = ExplorerTab;
                ResetFilters_Click(this, new());
                await BrowseAsync(path);
            }
            finally { _openingFinding = false; }
        };
        UpdateCleanupSelection();
    }

    private void ResetGuidedCleanup()
    {
        if (_calculatingCleanup) _operationCancellation?.Cancel();
        CleanupReport.Reset();
        GuidedResult.Visibility = Visibility.Collapsed;
        GuidedFailures.ItemsSource = null;
        CleanupActionStatus.Text = "";
        CleanupScroll.ScrollToTop();
        UpdateCleanupSelection();
    }

    private void EnsureGuidedAnalysis()
    {
        if (!_closing && !IsPreviewMode && CurrentSection == Section.Cleanup && !CleanupReport.HasReport &&
            _result is not null && !_busy && !_scanning) _ = CalculateCleanupAsync(_result);
    }

    private async void CalculateCleanup_Click(object sender, RoutedEventArgs e)
    {
        if (_busy || _scanning) return;
        if (DrivePicker.SelectedItem is not DriveChoice)
        {
            CleanupIntro.Text = "Choisissez d’abord un disque local accessible.";
            return;
        }
        if (_result is null) ScanButton_Click(sender, e);
        else await CalculateCleanupAsync(_result);
    }

    private async Task CalculateCleanupAsync(ScanResult scan)
    {
        if (DrivePicker.SelectedItem is not DriveChoice drive || _busy || _scanning) return;
        var volume = _volumeGeneration;
        using var cancel = new CancellationTokenSource();
        _operationCancellation = cancel;
        _calculatingCleanup = true;
        SetBusy(true);
        GuidedStep.Text = "Répartition de l’espace occupé…";
        GuidedBar.Value = 0;
        GuidedProgress.Visibility = Visibility.Visible;
        CleanupScroll.ScrollToTop();
        bool Current() => !_closing && volume == _volumeGeneration && ReferenceEquals(cancel, _operationCancellation);
        var progress = new Progress<(string Step, double Fraction)>(value =>
        {
            if (!Current() || cancel.IsCancellationRequested) return;
            GuidedStep.Text = value.Step;
            GuidedBar.Value = value.Fraction;
        });
        try
        {
            var report = await Task.Run(() =>
            {
                var map = StorageMap.Build(scan, drive.Capacity ?? 0, drive.Free is null ? 0 : drive.AvailableBytes, cancel.Token);
                var items = GuidedCleanupAnalyzer.Analyze(scan, cancel.Token, progress);
                return (map, items);
            }, cancel.Token);
            cancel.Token.ThrowIfCancellationRequested();
            if (!Current()) return;
            // A blocked installer must not reappear as an ordinary selectable download.
            var explained = report.items.Select(item => item.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
            _cleanup.ReplaceAll(_cleanup.Where(item => !CoveredBy(explained, item.Path)).ToArray());
            CleanupActionStatus.Text = "";
            CleanupReport.Present(report.map, report.items);
            FilterGuidedReport();
            RefreshSectionHeading();
            ScanStatusText.Text = "Nettoyage calculé. Examinez les suggestions avant de choisir.";
        }
        catch (OperationCanceledException)
        {
            if (Current()) ScanStatusText.Text = "Calcul annulé. Aucun élément déplacé.";
        }
        catch (Exception error)
        {
            Diagnostics.Write("nettoyage-conseillé", error);
            if (Current()) ScanStatusText.Text = "Calcul interrompu. " + error.Message;
        }
        finally
        {
            _calculatingCleanup = false;
            _operationCancellation = null;
            GuidedProgress.Visibility = Visibility.Collapsed;
            SetBusy(false);
            if (CurrentSection == Section.Cleanup && volume == _volumeGeneration && (cancel.IsCancellationRequested || !CleanupReport.HasReport))
                CleanupIntro.Text = ScanStatusText.Text;
        }
    }

    private void FilterGuidedReport() => CleanupReport.ApplyFilter(SectionFilter(Section.Cleanup),
        (ResultSort.SelectedItem as SortChoice)?.Order ?? ResultOrder.Largest);

    internal static bool CoveredBy(HashSet<string> roots, string path)
    {
        for (string? part = path; part is not null; part = Path.GetDirectoryName(part))
            if (roots.Contains(part)) return true;
        return false;
    }

    private void UpdateCleanupSelection()
    {
        if (_changingCleanupSelection || CleanupSelectionText is null) return;
        var idle = !_busy && !_scanning;
        var guided = GuidedCleanupAnalyzer.WithoutNested(CleanupReport.Selection);
        var paths = guided.Select(item => item.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var directories = guided.Where(item => item.IsDirectory).ToArray();
        var count = guided.Count;
        var bytes = GuidedCleanupAnalyzer.Bytes(guided);
        foreach (var item in CleanupGrid.SelectedItems.OfType<CleanupCandidate>())
        {
            if (!paths.Add(item.Path) || directories.Any(folder => DeletionSafetyPolicy.IsWithin(item.Path, folder.Path))) continue;
            bytes += Math.Min(long.MaxValue - bytes, item.Size);
            count++;
        }
        CleanupSelectionText.Text = count == 0 ? "Aucun élément choisi" : $"{count:N0} {(count == 1 ? "élément choisi" : "éléments choisis")} · jusqu’à {SizeFormatter.Format(bytes)}";
        CleanButton.IsEnabled = ClearCleanupButton.IsEnabled = count > 0 && idle;
        CalculateCleanupButton.IsEnabled = CleanupReport.IsEnabled = CleanupGrid.IsEnabled = idle;
        ClearCleanupButton.Visibility = count > 0 ? Visibility.Visible : Visibility.Collapsed;
        RefreshCleanupPresentation();
        CalculateCleanupButton.Content = CleanupReport.HasReport ? "Recalculer" : "Calculer le nettoyage";
        CleanupIntro.Text = _scanning ? "Le nettoyage sera calculé à la fin de l’analyse."
            : CleanupReport.HasReport ? "Rien ne part à la Corbeille sans votre confirmation."
            : "Découvrez ce qui remplit votre disque et ce que vous pouvez récupérer.";
    }

    internal static CleanupPlan PrepareCleanup(IReadOnlyList<ScanEntry> entries, IReadOnlyList<CleanupCandidate>? candidates,
        IReadOnlyList<GuidedFinding>? guided, CancellationToken token)
    {
        var prepared = CleanupOperations.Prepare(entries, candidates, token);
        var findings = new Dictionary<string, GuidedFinding>(StringComparer.OrdinalIgnoreCase);
        if (candidates is not { Count: > 0 }) return new(prepared, findings);
        var selected = (guided ?? []).ToDictionary(item => item.Path, StringComparer.OrdinalIgnoreCase);
        var byPath = candidates.ToDictionary(item => item.Path, StringComparer.OrdinalIgnoreCase);
        var ready = new List<CleanupSelection>();
        var skipped = prepared.Skipped.ToList();
        foreach (var selection in prepared.Ready)
        {
            token.ThrowIfCancellationRequested();
            var path = selection.Entry.Path;
            var finding = selected.GetValueOrDefault(path) ?? GuidedCleanupAnalyzer.Recognized(byPath[path], token);
            try
            {
                if (!finding.CanSelect)
                    throw new IOException(finding.Checks.FirstOrDefault(check => check.Level == GuidedCheckLevel.Blocking)?.Text ?? "Élément protégé.");
                if (finding.Candidate.Snapshot != selection.Identity) throw new IOException("Identité différente de l’analyse.");
                if (finding.Kind != GuidedFindingKind.RecognizedItem) GuidedCleanupAnalyzer.Revalidate(finding, token, selection.Identity);
                findings.Add(path, finding);
                ready.Add(selection with { Entry = selection.Entry with { Size = finding.Size } });
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            { skipped.Add(new(path, "exclu à la vérification", 0, error.Message)); }
        }
        return new(new(ready, skipped), findings);
    }

    private static Dictionary<string, long> MeasureFreeSpace(IEnumerable<string> paths)
    {
        var result = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        foreach (var root in paths.Select(Path.GetPathRoot).OfType<string>().Distinct(StringComparer.OrdinalIgnoreCase))
        {
            try { result[root] = new DriveInfo(root).AvailableFreeSpace; }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
        return result;
    }

    private void UpdateGuidedResult(IReadOnlyList<CleanupOutcome> moved, IReadOnlyList<CleanupOutcome> results,
        Dictionary<string, long> before, bool show)
    {
        var paths = moved.Select(item => item.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        CleanupReport.RemoveMoved(paths);
        FilterGuidedReport();
        UpdateCleanupSelection();
        if (!show) return;
        var after = MeasureFreeSpace(before.Keys);
        GuidedResultTitle.Text = $"{moved.Count:N0} élément(s) dans la Corbeille · {SizeFormatter.Format(moved.Sum(item => item.Bytes))}";
        var space = before.Select(pair => after.TryGetValue(pair.Key, out var now)
            ? $"{pair.Key}   {SizeFormatter.Format(pair.Value)} libres au départ, {SizeFormatter.Format(now)} maintenant."
            : $"{pair.Key}   Mesure indisponible.");
        GuidedResultSpace.Text = string.Join("\n", space.Append("L’espace sera récupéré une fois la Corbeille vidée."));
        GuidedFailures.ItemsSource = results.Where(item => item.Status != "corbeille" || item.Error is not null)
            .Select(item => $"{item.Path} — {item.Error ?? item.Status}").ToArray();
        GuidedResult.Visibility = Visibility.Visible;
        CleanupScroll.ScrollToTop();
    }

    private void HideGuidedResult_Click(object sender, RoutedEventArgs e) => GuidedResult.Visibility = Visibility.Collapsed;
}

internal sealed record CleanupPlan(CleanupPreparation Preparation, IReadOnlyDictionary<string, GuidedFinding> Findings)
{
    internal void Revalidate(CleanupSelection selection, CancellationToken token)
    {
        if (Findings.TryGetValue(selection.Entry.Path, out var item)) GuidedCleanupAnalyzer.Revalidate(item, token, selection.Identity);
    }
}
