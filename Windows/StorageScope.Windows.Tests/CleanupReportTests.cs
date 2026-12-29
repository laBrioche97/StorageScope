using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using StorageScope.Windows;

internal static class CleanupReportTests
{
    internal static void Run(MainWindow window, string root, string? destination, Action<string, Action> test)
    {
        var report = (CleanupReportView)window.FindName("CleanupReport");
        var scroll = (ScrollViewer)window.FindName("CleanupScroll");
        var search = (TextBox)window.FindName("ListSearch");
        var tabs = (TabControl)window.FindName("MainTabs");
        var button = (Button)window.FindName("CleanButton");
        var clean = (DataGrid)window.FindName("CleanupGrid");
        var title = (TextBlock)window.FindName("CleanupSelectionText");
        var path = Path.Combine(root, "Éditeur-Setup.exe");
        File.WriteAllText(path, "downloaded installer");
        var candidate = new CleanupCandidate(path, "Installateur", 4096, false, Snapshot: DeletionSafetyPolicy.Capture(path));
        var installer = new GuidedFinding(GuidedFindingKind.Installers, candidate, "Éditeur-Setup.exe",
            "Installateur téléchargé.", "Le programme reste installé.", "Restaurez le fichier depuis la Corbeille.",
            [new(GuidedCheckLevel.Attention, "Vérifiez que l’installation est terminée.")]) { Profile = root };
        var blocked = new GuidedFinding(GuidedFindingKind.DockerDisk,
            new CleanupCandidate(@"C:\Docker\docker_data.vhdx", "Disque Docker", 12000000000, false),
            "Disque virtuel de Docker", "Disque géré par Docker.", "Vos conteneurs peuvent disparaître.",
            "Utilisez Docker Desktop.", [new(GuidedCheckLevel.Blocking, "Disque utilisé par Docker Desktop.")]);
        var map = new StorageMap(512000000000, 212000000000, [
            new("Vos fichiers", "Documents, photos et vidéos de votre compte.", "\uE8A5", 180000000000,
                [new(@"C:\Utilisateurs\Camille\Documents", 80000000000)]),
            new("Applications", "Les programmes installés se désinstallent dans « Applications et jeux ».", "\uE71D", 120000000000,
                [new(@"C:\Program Files", 120000000000)])]);
        void Layout()
        {
            window.UpdateLayout();
            window.Dispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
            window.UpdateLayout();
        }
        void Capture(string name)
        {
            if (destination is null) return;
            Directory.CreateDirectory(destination);
            var view = (Grid)window.Content;
            view.Background = (Brush)Application.Current.Resources["PageBrush"];
            Layout();
            var image = new RenderTargetBitmap((int)view.ActualWidth + 36, (int)view.ActualHeight + 36, 96, 96, PixelFormats.Pbgra32);
            var background = new DrawingVisual();
            using (var context = background.RenderOpen())
                context.DrawRectangle(view.Background, null, new Rect(0, 0, image.PixelWidth, image.PixelHeight));
            image.Render(background);
            image.Render(view);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(image));
            using var file = File.Create(Path.Combine(destination, name + ".png"));
            encoder.Save(file);
        }
        test("guided view starts empty, expands the disk map and disables protected items", () =>
        {
            tabs.SelectedItem = window.FindName("CleanupTab");
            window.Width = 1120; window.Height = 860;
            report.Present(map, [blocked, installer]);
            search.Text = " "; search.Clear();
            scroll.ScrollToTop();
            Layout();
            Require(report.VisibleCount == 2 && !button.IsEnabled && !report.Selection.Any());
            var boxes = Descendants<CheckBox>(report).ToArray();
            Require(boxes.Length == 2 && !boxes[0].IsEnabled && boxes[1].IsEnabled);
            report.Rows[0].Selected = true;
            Require(!button.IsEnabled && !report.Selection.Any());
            var first = Descendants<Button>(report).First(item => item.DataContext is CleanupReportView.MapRow);
            first.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Layout();
            Require(Descendants<Button>(report).Any(item => item.IsVisible && Equals(item.Content, "Explorateur")));
            Capture("windows-guided-map");
        });
        test("guided choices survive filtering and details, then clear together with classic choices", () =>
        {
            var box = Descendants<CheckBox>(report).Single(item => item.IsEnabled);
            box.IsChecked = true;
            Layout();
            Require(report.Selection.Single() == installer && button.IsEnabled);
            search.Text = "Docker";
            Require(report.VisibleCount == 1 && report.Selection.Single() == installer);
            search.Clear(); Layout();
            var details = Descendants<Button>(report).Last(item => Equals(item.Content, "Détails"));
            details.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Layout();
            Require(report.Rows[1].Expanded && Descendants<TextBlock>(report).Any(item => item.Text == installer.Recovery && item.IsVisible));
            details.BringIntoView();
            scroll.ScrollToVerticalOffset(details.TranslatePoint(new Point(), scroll).Y + scroll.VerticalOffset - 10);
            Layout();
            Capture("windows-guided-details");
            clean.SelectedIndex = 0;
            Require(title.Text.StartsWith("2 "));
            ((Button)window.FindName("ClearCleanupButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Require(!button.IsEnabled && !report.Selection.Any() && clean.SelectedItems.Count == 0);
        });
        test("guided review handles skipped files and rechecks even a newly shared handle after confirmation", () =>
        {
            var entry = new ScanEntry(path, installer.Title, installer.Size, false, null, StorageCategory.ArchivesInstallers);
            CleanupPlan Prepare() => MainWindow.PrepareCleanup([entry], [candidate], [installer], default);
            var plan = Prepare();
            var review = new CleanupReview(plan);
            Require(review.Confirm.IsEnabled && review.Steps.Items.Count == 1);
            review.Close();
            using var opened = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var rejected = new CleanupReview(Prepare());
            Require(!rejected.Confirm.IsEnabled && rejected.Steps.Items.Count == 1);
            rejected.Close();
            var called = false;
            var outcome = CleanupOperations.ExecuteAsync(plan.Preparation.Ready, new Progress<int>(), default, _ => called = true,
                _ => { }, plan.Revalidate).GetAwaiter().GetResult();
            Require(!called && outcome.Single().Status == "échec" && File.Exists(path));
            Require(MainWindow.CoveredBy([root], path) && !MainWindow.CoveredBy([root], root + "-other"));
        });
        report.Reset();
        scroll.ScrollToTop();
        tabs.SelectedItem = window.FindName("OverviewTab");
    }

    private static IEnumerable<T> Descendants<T>(DependencyObject parent) where T : DependencyObject
    {
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
        {
            var child = VisualTreeHelper.GetChild(parent, index);
            if (child is T item) yield return item;
            foreach (var nested in Descendants<T>(child)) yield return nested;
        }
    }

    private static void Require(bool value, [System.Runtime.CompilerServices.CallerLineNumber] int line = 0)
    {
        if (!value) throw new InvalidOperationException("Guided cleanup UI regression at line " + line);
    }
}
