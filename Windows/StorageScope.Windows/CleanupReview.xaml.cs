using System.IO;
using System.Windows;

namespace StorageScope.Windows;

internal partial class CleanupReview : Window
{
    private sealed record Step(string Title, string Path, string Size, string Consequence);

    internal CleanupReview(CleanupPlan plan)
    {
        InitializeComponent();
        var ready = plan.Preparation.Ready;
        var skipped = plan.Preparation.Skipped;
        Confirm.IsEnabled = ready.Count != 0;
        Headline.Text = ready.Count == 0 ? "Rien ne peut être déplacé" : $"Mettre {ready.Count:N0} élément(s) à la Corbeille ?";
        Summary.Text = ready.Count == 0 ? "Vérifiez les raisons ci-dessous puis relancez l’analyse."
            : $"Jusqu’à {SizeFormatter.Format(ready.Sum(item => item.Entry.Size))} à récupérer après vidage. Vous pouvez restaurer chaque élément tant qu’il reste dans la Corbeille.";
        if (skipped.Count > 0) Summary.Text += $" {skipped.Count:N0} élément(s) exclu(s).";
        Steps.ItemsSource = skipped.Select(item => new Step(Path.GetFileName(item.Path), item.Path, "À garder",
            "Ne sera pas déplacé. " + item.Error)).Concat(ready.Select(item =>
        {
            var finding = plan.Findings.GetValueOrDefault(item.Entry.Path);
            var warnings = finding?.Checks.Where(check => check.Level == GuidedCheckLevel.Attention).Select(check => check.Text) ?? [];
            var consequence = finding?.Consequence ?? (item.Entry.IsDirectory
                ? "Ce dossier et tout son contenu seront déplacés." : "Ce fichier quittera son emplacement actuel.");
            if (item.Keeper is not null) consequence += "\nExemplaire conservé dans " + item.Keeper;
            return new Step(finding?.Title ?? item.Entry.Name, item.Entry.Path, item.Entry.DisplaySize,
                string.Join("\n", warnings.Prepend(consequence)));
        })).ToArray();
        Loaded += (_, _) => Cancel.Focus();
    }

    private void Confirm_Click(object sender, RoutedEventArgs e)
    {
        if (Confirm.IsEnabled) DialogResult = true;
    }
}
