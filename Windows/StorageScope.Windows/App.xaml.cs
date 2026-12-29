using System.Windows;
using System.IO;
using System.Windows.Media;
using Microsoft.Win32;

namespace StorageScope.Windows;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        ApplyTheme();
        if (e.Args.Contains("--verify-installation"))
        {
            try
            {
                if (Environment.GetEnvironmentVariable("CI") == "true" && Environment.GetEnvironmentVariable("STORAGESCOPE_TEST_HEALTH_FAILURE") == "1") throw new IOException("Injected isolated-runner health failure.");
                var window = new MainWindow(); window.Measure(new Size(1120, 800)); window.Arrange(new Rect(0, 0, 1120, 800)); Shutdown(0);
            }
            catch (Exception error) { Diagnostics.Write("installation-health", error); Shutdown(1); }
            return;
        }
        SystemEvents.UserPreferenceChanged += OnPreferenceChanged;
        base.OnStartup(e);
        var main = new MainWindow();
        main.Show();
        if (Diagnostics.PreviousCrash) main.ShowDiagnosticNotice();
    }
    protected override void OnExit(ExitEventArgs e) { SystemEvents.UserPreferenceChanged -= OnPreferenceChanged; base.OnExit(e); }
    private void OnPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
    {
        if (!Dispatcher.HasShutdownStarted) Dispatcher.BeginInvoke(() => { if (!Dispatcher.HasShutdownStarted) ApplyTheme(); });
    }
    private void ApplyTheme()
    {
        var dark = (Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) as int?) == 0;
        ApplyPalette(dark, SystemParameters.HighContrast);
    }
    internal void ApplyPalette(bool dark, bool highContrast)
    {
        // Keep the two desktop apps on the same sRGB surfaces. Foreground
        // and background pairs must switch together in Windows High Contrast.
        void Set(string key, string light, string night, Brush system)
        {
            Resources[key] = highContrast ? system : new SolidColorBrush((Color)ColorConverter.ConvertFromString(dark ? night : light));
        }
        Set("PageBrush", "#F5F6FA", "#16181F", SystemColors.WindowBrush);
        Set("PanelBrush", "#FFFFFF", "#20232C", SystemColors.WindowBrush);
        Set("InputBrush", "#F5F6FA", "#292D38", SystemColors.ControlBrush);
        Set("BorderBrush", "#DFE3EB", "#383D49", SystemColors.WindowTextBrush);
        Set("TextBrush", "#1A1D29", "#F4F5FA", SystemColors.WindowTextBrush);
        Set("MutedBrush", "#596174", "#B9BFCE", SystemColors.WindowTextBrush);
        Set("AccentBrush", "#B42261", "#B42261", SystemColors.HighlightBrush);
        Set("AccentTextBrush", "#FFFFFF", "#FFFFFF", SystemColors.HighlightTextBrush);
        Set("SidebarBrush", "#F0F2F7", "#1C1F27", SystemColors.WindowBrush);
        Set("ActiveTextBrush", "#A41854", "#FF96C2", SystemColors.HighlightTextBrush);
        Set("SelectionBrush", "#FBE5EF", "#4C263B", SystemColors.HighlightBrush);
        Set("SelectionTextBrush", "#1A1D29", "#F4F5FA", SystemColors.HighlightTextBrush);
        Set("TrackBrush", "#E5E8F0", "#3B404E", SystemColors.ControlDarkBrush);
        Set("ThumbBrush", "#B7BDCC", "#646B80", SystemColors.WindowTextBrush);
        Set("HoverBrush", "#F2F4F8", "#292D38", SystemColors.ControlBrush);
        Set("GaugeBrush", "#B42261", "#FF96C2", SystemColors.HighlightBrush);
        Set("WarningGaugeBrush", "#D66A1D", "#FFAD65", SystemColors.HighlightBrush);
        Set("SelectionMutedBrush", "#653A51", "#E6B9D2", SystemColors.HighlightTextBrush);
    }
}
