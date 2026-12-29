using System.Collections.ObjectModel;
using System.IO;
using System.Windows.Media;

namespace StorageScope.Windows;

public enum StorageCategory
{
    Applications,
    ApplicationData,
    Images,
    Videos,
    Audio,
    Documents,
    ArchivesInstallers,
    Development,
    VirtualMachines,
    Backups,
    MailMessages,
    CachesLogs,
    SystemLibraries,
    Other
}

public sealed record ScanEntry(
    string Path,
    string Name,
    long Size,
    bool IsDirectory,
    DateTime? Modified,
    StorageCategory Category)
{
    public bool HasKnownSize { get; init; } = true;
    public bool IsOnlineOnly { get; init; }
    public override string ToString() => Name;
    public string DisplaySize => IsOnlineOnly ? "En ligne uniquement" : HasKnownSize ? SizeFormatter.Format(Size) : "Taille inconnue";
    [System.Text.Json.Serialization.JsonIgnore]
    public string IconGlyph => IsOnlineOnly ? "\uE753" : IsDirectory ? "\uE8B7" : CategoryVisuals.Glyph(Category);
    [System.Text.Json.Serialization.JsonIgnore]
    public Brush IconBrush => CategoryVisuals.Ink(IsDirectory ? StorageCategory.Documents : Category);
    [System.Text.Json.Serialization.JsonIgnore]
    public string ParentFolder => System.IO.Path.GetDirectoryName(Path) ?? Path;
    [System.Text.Json.Serialization.JsonIgnore]
    public string ModifiedDate => Modified?.ToString("d") ?? "—";
    public string Type => IsDirectory ? "Dossier" : CategoryLabels.Name(Category);
    public string CategoryName => CategoryLabels.Name(Category);
}

public sealed record CategoryResult(StorageCategory Category, long Bytes, long FileCount)
{
    public override string ToString() => Name;
    [System.Text.Json.Serialization.JsonIgnore]
    public string IconGlyph => CategoryVisuals.Glyph(Category);
    [System.Text.Json.Serialization.JsonIgnore]
    public Brush IconBrush => CategoryVisuals.Ink(Category);
    public string Name => CategoryLabels.Name(Category);
    public string DisplaySize => SizeFormatter.Format(Bytes);
    public string Details => $"{FileCount:N0} fichiers";
}

public sealed record CategoryTile(CategoryResult Result, double Percent)
{
    public string Name => Result.Name;
    public string Title => Result.Category switch
    {
        StorageCategory.ArchivesInstallers => "Archives",
        StorageCategory.Other => "Autres",
        _ => Name
    };
    public string DisplaySize => Result.DisplaySize;
    public string Details => Result.FileCount == 1 ? "1 fichier" : $"{Result.FileCount:N0} fichiers";
    public string Share => Percent is > 0 and < 1 ? $"{Percent:N1} %" : $"{Percent:N0} %";
    public IReadOnlyList<ScanEntry> Samples { get; init; } = [];
}

public sealed record CleanupCandidate(string Path, string Reason, long Size, bool IsDirectory,
    string Group = "À examiner", string Consequence = "Vérifiez le contenu avant de le déplacer vers la Corbeille.",
    bool Recommended = false, string? DuplicateKeeper = null, FileSnapshot? Snapshot = null,
    FileSnapshot? KeeperSnapshot = null, GameCacheAuthorization? GameCache = null)
{
    public override string ToString() => Name;
    private StorageCategory IconCategory => Group.Contains("Cache", StringComparison.OrdinalIgnoreCase) || Group.Contains("temporaire", StringComparison.OrdinalIgnoreCase) ? StorageCategory.CachesLogs : CategoryClassifier.Classify(Path);
    [System.Text.Json.Serialization.JsonIgnore]
    public string IconGlyph => CategoryVisuals.Glyph(IconCategory);
    [System.Text.Json.Serialization.JsonIgnore]
    public Brush IconBrush => CategoryVisuals.Ink(IconCategory);
    public string Name => System.IO.Path.GetFileName(Path.TrimEnd('\\'));
    public string DisplaySize => SizeFormatter.Format(Size);
}

public sealed record InstalledApplication(string Name, string? Publisher, string? Version, string? InstallLocation, string? UninstallCommand,
    string Provider = "Application", string? ProductId = null, string? RegistrationPath = null, string? PackageFullName = null,
    string? ManifestPath = null, FileSnapshot? ManifestSnapshot = null, long? EstimatedBytes = null, string? IconLocation = null,
    string? EpicNamespace = null, string? EpicCatalogId = null)
{
    public string Details => string.Join(" · ", new[] { Publisher, Version }.Where(value => !string.IsNullOrWhiteSpace(value)));
    public string Source => Provider;
    public string Subtitle => string.IsNullOrWhiteSpace(Version) ? Provider : $"v{Version} · {Provider}";
    public string DiskSpace => EstimatedBytes is long bytes
        ? (SizeStatus.StartsWith("Partielle", StringComparison.Ordinal) ? "≥ " : "") + SizeFormatter.Format(bytes)
        : SizeStatus;
    public string Measurement => SharedInstallLocation ? "Dossier partagé" : EstimatedBytes is null ? "" : SizeStatus switch
    {
        "Taille déclarée" => "Déclarée",
        "Partielle (au moins)" => "Partielle",
        "Mesurée pendant l’analyse" => "Mesurée",
        _ => SizeStatus
    };
    public bool HasInstallLocation => !string.IsNullOrWhiteSpace(InstallLocation) && System.IO.Path.IsPathFullyQualified(InstallLocation);
    public string FolderLabel => HasInstallLocation ? InstallLocation! : "Emplacement non déclaré";
    // A description of the official route, never a promise that a product can be removed.
    // The provider checks the current installation again when the user requests a review.
    public string RemovalMethod => Provider is "Steam" or "Epic" ? "Via " + Provider
        : PackageFullName is not null ? "Via Windows"
        : string.IsNullOrWhiteSpace(UninstallCommand) ? "À vérifier" : "Méthode officielle";
    public string RemovalExplanation => Provider is "Steam" or "Epic"
        ? $"Le lanceur {Provider} vous demandera de confirmer la désinstallation."
        : "La méthode officielle sera vérifiée avant toute action. La taille libérée peut varier.";
    public long SortSize => EstimatedBytes ?? 0;
    public bool HasKnownSize => EstimatedBytes.HasValue;
    public string SizeStatus { get; init; } = EstimatedBytes.HasValue ? "Taille déclarée" : "Calcul en cours";
    public bool SharedInstallLocation { get; init; }
    public string DisplaySize => (EstimatedBytes is long size ? $"{SizeFormatter.Format(size)} · {SizeStatus}" : SizeStatus) + (SharedInstallLocation ? " · Dossier partagé" : "");
    public ImageSource Icon { get; init; } = ApplicationIcons.Fallback;
    // UI Automation must never stringify a decoder owned by an inventory worker.
    public override string ToString() => Name;
}

public sealed class ScanResult
{
    public required string Root { get; init; }
    public required IReadOnlyDictionary<string, long> DirectorySizes { get; init; }
    public required IReadOnlyList<ScanEntry> LargestFiles { get; init; }
    public required IReadOnlyList<CategoryResult> Categories { get; init; }
    public required IReadOnlyList<CleanupCandidate> CleanupCandidates { get; init; }
    public required long IdentifiedBytes { get; init; }
    public required long FilesScanned { get; init; }
    public required long DirectoriesScanned { get; init; }
    public required long AccessErrors { get; init; }
    public bool CleanupTruncated { get; init; }
    public IReadOnlyDictionary<StorageCategory, IReadOnlyList<ScanEntry>> CategoryFiles { get; init; } = new Dictionary<StorageCategory, IReadOnlyList<ScanEntry>>();
}

public sealed record ScanProgress(long Files, long Directories, long Bytes, long Errors, string CurrentPath, double Fraction, string? Stage = null);

public static class SizeFormatter
{
    public static string Format(long bytes)
    {
        string[] units = ["octets", "Ko", "Mo", "Go", "To", "Po"];
        var value = Math.Max(0, bytes);
        var index = 0;
        double display = value;
        while (display >= 1024 && index < units.Length - 1)
        {
            display /= 1024;
            index++;
        }
        if (value == 1) return "1 octet";
        return index >= 3 ? $"{display:#,0.##} {units[index]}" : $"{display:#,0.#} {units[index]}";
    }
}

public static class CategoryLabels
{
    public static string Name(StorageCategory category) => category switch
    {
        StorageCategory.Applications => "Applications",
        StorageCategory.ApplicationData => "Données d’applications",
        StorageCategory.Images => "Images",
        StorageCategory.Videos => "Vidéos",
        StorageCategory.Audio => "Audio",
        StorageCategory.Documents => "Documents",
        StorageCategory.ArchivesInstallers => "Archives et installateurs",
        StorageCategory.Development => "Développement",
        StorageCategory.VirtualMachines => "VM et conteneurs",
        StorageCategory.Backups => "Sauvegardes",
        StorageCategory.MailMessages => "Mail et messages",
        StorageCategory.CachesLogs => "Caches et journaux",
        StorageCategory.SystemLibraries => "Système et bibliothèques",
        _ => "Autres fichiers identifiés"
    };
}
