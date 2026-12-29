using System.Globalization;
using System.IO;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using StorageScope.Windows;

internal static class DesktopLayoutTests
{
    private const BindingFlags Private = BindingFlags.Instance | BindingFlags.NonPublic;
    private const long Unit = 1L << 30;

    internal static void Run(App app, string? destination, Action<string, Action> test)
    {
        var window = new MainWindow
        {
            IsPreviewMode = true, ShowActivated = false, ShowInTaskbar = false, WindowStyle = WindowStyle.None,
            ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.Manual, Left = -20_000, Top = -20_000
        };
        var root = (Grid)window.Content;
        root.HorizontalAlignment = HorizontalAlignment.Left;
        root.VerticalAlignment = VerticalAlignment.Top;
        T Find<T>(string name) where T : class => (T)window.FindName(name);
        void Set(string name, object value) => typeof(MainWindow).GetField(name, Private)!.SetValue(window, value);
        void Invoke(string method, params object[] values) => typeof(MainWindow).GetMethod(method, Private)!.Invoke(window, values);
        void Click(string name) => Find<Button>(name).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        void Layout()
        {
            window.UpdateLayout();
            window.Dispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
            window.UpdateLayout();
        }
        void View(string section, int width, int height, bool dark)
        {
            app.ApplyPalette(dark, false);
            root.Background = (Brush)app.Resources["PageBrush"];
            // The desktop of a headless Windows agent can be smaller than the test viewport.
            window.MinWidth = width; window.MinHeight = height;
            window.Width = width; window.Height = height;
            root.Width = width; root.Height = height;
            Find<TabControl>("MainTabs").SelectedItem = Find<TabItem>(section + "Tab");
            Layout();
            Require(root.ActualWidth == width && root.ActualHeight == height, $"viewport {root.ActualWidth}×{root.ActualHeight}, expected {width}×{height}");
            Require(root.TranslatePoint(new Point(), window) == new Point(), "viewport must start at the origin");
        }
        void Capture(string name)
        {
            if (destination is null) return;
            Directory.CreateDirectory(destination);
            var image = new RenderTargetBitmap((int)root.ActualWidth, (int)root.ActualHeight, 96, 96, PixelFormats.Pbgra32);
            image.Render(root);
            var encoder = new PngBitmapEncoder(); encoder.Frames.Add(BitmapFrame.Create(image));
            using var file = File.Create(Path.Combine(destination, "windows-" + name + ".png"));
            encoder.Save(file);
        }
        try
        {
            var drive = Find<ComboBox>("DrivePicker");
            var volume = new DriveChoice(@"C:\", "sample", "Disque local", 512 * Unit, 164 * Unit);
            drive.ItemsSource = new[] { volume };
            drive.SelectedIndex = 0;
            window.Show();
            Invoke("UpdateVolumeHeader");
            Find<Button>("RecycleBinButton").Content = "Corbeille · 205 Ko";
            View("Overview", 740, 560, false);
            Capture("overview-empty");
            View("Cleanup", 740, 560, true);
            Require(Find<StackPanel>("CleanupWelcome").IsVisible && Find<Button>("WelcomeCalculateButton").IsEnabled, "cleanup welcome action");
            Capture("cleanup-empty");
            var result = Result();
            var inventory = Applications();
            Set("_result", result); Set("_allApplications", inventory);
            Invoke("PopulateResult", result);
            var apps = Find<DataGrid>("ApplicationsGrid");
            var search = Find<TextBox>("ListSearch");
            var gallery = Find<ItemsControl>("CategoryCards");
            test("desktop navigation, inspection and search adapt to a compact window", () =>
            {
                View("Applications", 1120, 800, false);
                Require(apps.Items.Count == 8 && apps.SelectedIndex == 0, "inventory selection");
                Require(Find<Border>("InventoryInspector").IsVisible, $"full inspector, window {window.ActualWidth}, viewport {root.ActualWidth}, selected {apps.SelectedIndex}");
                Require(Find<ProgressBar>("DiskUsage").Value == 348d / 512, "disk gauge");
                Require(Find<Border>("NavigationPanel").IsVisible, "pinned navigation");
                search.Text = "Photos"; Layout();
                Require(apps.Items.Count == 1 && apps.SelectedItem is InstalledApplication { Name: "Photos" }, "filtered selection");
                search.Text = "absent"; Layout();
                Require(Find<StackPanel>("EmptyInventory").IsVisible && !Find<Button>("UninstallButton").IsEnabled, "empty state");
                Click("ClearSearch"); Layout();
                Require(apps.Items.Count == 8 && Find<Button>("UninstallButton").IsEnabled, "reset inventory");
                View("Applications", 740, 560, true);
                Require(!Find<Border>("NavigationPanel").IsVisible && !Find<Border>("InventoryInspector").IsVisible, "compact details");
                Require(Find<Button>("AppDetailsButton").IsVisible && apps.ActualHeight >= 4 * apps.RowHeight, "four application rows");
                Click("NavigationToggle"); Layout();
                Require(Find<Border>("NavigationPanel").IsVisible && Find<Border>("NavigationBackdrop").IsVisible, "navigation overlay");
                Find<ListBox>("SectionNavigation").SelectedIndex = 1; Layout();
                Require(!Find<Border>("NavigationPanel").IsVisible && Find<TabItem>("OverviewTab").IsSelected, "overlay dismissal");
            });
            test("file details adapt without obscuring the list or enabling cloud cleanup", () =>
            {
                var files = Find<DataGrid>("LargestFilesGrid");
                var inspector = Find<Border>("FileInspector");
                var details = Find<Button>("FileDetailsButton");
                var review = Find<Button>("ReviewFilesButton");
                View("Overview", 1120, 800, false);
                files.SelectedIndex = 0; Layout();
                Require(inspector.IsVisible && !details.IsVisible && review.IsEnabled, "inline file details");
                Require(files.ActualWidth >= 500, "readable names with file details");
                Capture("file-1120-light");
                View("Overview", 740, 560, false);
                Require(!inspector.IsVisible && details.IsVisible && files.ActualHeight >= 154, "compact file details");
                Require(Find<Grid>("OverviewBreakdown").IsVisible && !Find<StackPanel>("OverviewCapacity").IsVisible, "compact disk summary");
                Capture("file-740-light");
                files.SelectedItems.Add(files.Items[1]); Layout();
                Require(!details.IsVisible && review.IsEnabled && Find<TextBlock>("FileSelectionSummary").Text.Contains("2 éléments"), "selection summary");
                files.SelectedItems.Clear();
                var source = (ResultCollection<ScanEntry>)files.ItemsSource;
                var cloud = result.LargestFiles[0] with { IsOnlineOnly = true };
                source.Add(cloud); files.SelectedItem = cloud; Layout();
                Require(ReferenceEquals(files.SelectedItem, cloud) && !review.IsEnabled, "online-only review disabled");
                files.SelectedItems.Clear(); source.Remove(cloud); Layout();
                Require(!Find<DockPanel>("FileSelectionBar").IsVisible, "empty selection");
            });
            test("category cards filter and open the correct list without losing other sections", () =>
            {
                View("Overview", 1120, 800, false);
                Require(Find<ItemsControl>("OverviewCategories").Items.Count == 4, "overview contributors");
                Click("ViewCategories"); Layout();
                Require(gallery.IsVisible && gallery.Items.Count == 9, "category gallery");
                search.Text = "Annexe"; Layout();
                Require(gallery.Items.Count == 1 && ((CategoryTile)gallery.Items[0]).Result.Category == StorageCategory.Documents,
                    "search includes files beyond the three samples on the card");
                search.Text = "Panorama"; Layout();
                Require(gallery.Items.Count == 1, "contributor query");
                var tile = (CategoryTile)gallery.Items[0];
                Require(tile.Result.Category == StorageCategory.Images && Math.Abs(tile.Percent - 3500d / 293) < 0.001, "category denominator");
                var card = FindButton((DependencyObject)gallery.ItemContainerGenerator.ContainerFromIndex(0)!);
                card.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); Layout();
                var files = Find<DataGrid>("CategoryFilesGrid");
                Require(files.IsVisible && files.Items.Count == 1 && ((ScanEntry)files.Items[0]).Category == StorageCategory.Images, "category detail");
                Require(files.Columns[1].ActualWidth >= 100, "category file size width");
                Capture("category-results");
                Click("CategoryMode"); Layout();
                Require(gallery.IsVisible && gallery.Items.Count == 9 && search.Text.Length == 0, "back to cards");
            });
            foreach (var (section, file) in new[] { ("Applications","apps"), ("Overview","overview"), ("Categories","categories") })
            foreach (var (width, height, dark) in new[] { (1120,800,false), (1120,800,true), (740,560,false) })
            {
                View(section, width, height, dark);
                if (section == "Applications") { apps.SelectedIndex = 0; apps.ScrollIntoView(apps.Items[0]); Layout(); }
                if (section == "Overview")
                {
                    var columns = Find<DataGrid>("LargestFilesGrid").Columns;
                    Require(columns[1].ActualWidth >= 100 && columns[2].ActualWidth >= 150, "file sizes and categories after resizing");
                }
                Capture($"{file}-{width}-{(dark ? "dark" : "light")}");
            }
            View("Explorer", 1120, 800, false);
            Invoke("ShowStorageChooser", "Choisissez un stockage pour ouvrir sa racine."); Layout();
            Capture("drives-1120-light");
        }
        finally { window.Close(); }
    }

    private static Button FindButton(DependencyObject view)
    {
        var pending = new Queue<DependencyObject>();
        pending.Enqueue(view);
        while (pending.TryDequeue(out var current))
        {
            if (current is Button button) return button;
            for (var i = 0; i < VisualTreeHelper.GetChildrenCount(current); i++) pending.Enqueue(VisualTreeHelper.GetChild(current, i));
        }
        throw new InvalidOperationException("Category card has no accessible button");
    }

    private static ScanResult Result()
    {
        var samples = new (StorageCategory Kind, string File, int Amount)[]
        {
            (StorageCategory.Videos, "Montage final.mov", 90), (StorageCategory.Applications, "Création.exe", 60),
            (StorageCategory.Documents,"Catalogue.pdf", 42), (StorageCategory.Images,"Panorama.tiff", 35),
            (StorageCategory.ArchivesInstallers,"Projets.zip",24), (StorageCategory.Audio,"Session.wav",16),
            (StorageCategory.Development,"Module.cs",12), (StorageCategory.ApplicationData,"Bibliothèque.db",9),
            (StorageCategory.Other,"Export.dat",5)
        };
        var files = samples.Select(sample => new ScanEntry(@"C:\Exemple\" + sample.File, sample.File, sample.Amount * Unit / 4, false, null, sample.Kind)).ToArray();
        return new ScanResult
        {
            Root = @"C:\", FilesScanned = 1350, DirectoriesScanned = 48, AccessErrors = 0, IdentifiedBytes = samples.Sum(item => item.Amount * Unit),
            DirectorySizes = new Dictionary<string, long>(), LargestFiles = files, CleanupCandidates = [],
            Categories = samples.Select(item => new CategoryResult(item.Kind, item.Amount * Unit, 150)).ToArray(),
            CategoryFiles = files.ToDictionary(file => file.Category, file => (IReadOnlyList<ScanEntry>)(file.Category == StorageCategory.Documents
                ? new[] { file, Document("Tableaux", 3), Document("Rapport", 2), Document("Annexe", 1) } : new[] { file }))
        };
        static ScanEntry Document(string name, int size) =>
            new(@"C:\Exemple\" + name + ".pdf", name + ".pdf", size * Unit, false, null, StorageCategory.Documents);
    }

    private static InstalledApplication[] Applications()
    {
        var names = new[] { "Création", "Musique", "Plans", "Notes", "Photos", "Calendrier", "Aperçu", "StorageScope" };
        var symbols = new[] { "\uE790", "\uE8D6", "\uE707", "\uE70B", "\uEB9F", "\uE787", "\uE721", "\uE80A" };
        return names.Select((name, i) =>
        {
            var visual = new DrawingVisual();
            using (var context = visual.RenderOpen())
            {
                var icon = new FormattedText(symbols[i], CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                    new Typeface("Segoe MDL2 Assets"), 54, CategoryVisuals.Ink((StorageCategory)i), 1);
                context.DrawText(icon, new Point((64 - icon.Width) / 2, (64 - icon.Height) / 2));
            }
            var image = new RenderTargetBitmap(64, 64, 96, 96, PixelFormats.Pbgra32);
            image.Render(visual); image.Freeze();
            return new InstalledApplication(name, "Éditeur", "1." + i, @"C:\Applications\" + name, null,
                Provider: "Application Windows", EstimatedBytes: (8 - i) * Unit)
                { SizeStatus = i == 2 ? "Partielle (au moins)" : "Mesurée", Icon = image };
        }).ToArray();
    }
    private static void Require(bool value, string condition)
    {
        if (!value) throw new InvalidOperationException("Desktop layout: " + condition);
    }
}
