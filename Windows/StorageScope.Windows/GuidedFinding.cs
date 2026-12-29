namespace StorageScope.Windows;

internal enum GuidedFindingKind
{
    ProjectOutput, ProjectCopies, Installers, ManualTools, PackageArchives,
    DockerDisk, Simulators, TemporaryWork, RecognizedItem
}

internal enum GuidedCheckLevel { Reassuring, Attention, Blocking }
internal sealed record GuidedCheck(GuidedCheckLevel Level, string Text);

internal sealed record GuidedFinding(GuidedFindingKind Kind, CleanupCandidate Candidate, string Title,
    string Summary, string Consequence, string Recovery, IReadOnlyList<GuidedCheck> Checks)
{
    internal string? OutputRoot { get; init; }
    internal string Profile { get; init; } = DeletionSafetyPolicy.Home;
    public string Path => Candidate.Path;
    public long Size => Candidate.Size;
    public bool IsDirectory => Candidate.IsDirectory;
    public bool IsBlocked => Checks.Any(check => check.Level == GuidedCheckLevel.Blocking);
    public bool CanSelect => !IsBlocked && Candidate.Snapshot is not null &&
        Kind is not (GuidedFindingKind.ProjectCopies or GuidedFindingKind.Simulators or GuidedFindingKind.DockerDisk);
    public string Group => GroupName(Kind);
    internal static string GroupName(GuidedFindingKind kind) => kind switch
    {
        GuidedFindingKind.ProjectOutput => "Résultats de compilation de vos projets",
        GuidedFindingKind.ProjectCopies => "Plusieurs copies d’un même projet",
        GuidedFindingKind.Installers => "Installateurs téléchargés",
        GuidedFindingKind.ManualTools => "Outils installés à la main",
        GuidedFindingKind.PackageArchives => "Paquets Python déjà téléchargés",
        GuidedFindingKind.DockerDisk => "Disque de Docker",
        GuidedFindingKind.Simulators => "Émulateurs Android",
        GuidedFindingKind.TemporaryWork => "Gros dossiers temporaires",
        _ => "Caches et fichiers reconnus"
    };
    public string Explanation => Kind switch
    {
        GuidedFindingKind.ProjectOutput => "Vos outils créent ces dossiers lors de la compilation ou de l’installation des dépendances.",
        GuidedFindingKind.ProjectCopies => "Ces dossiers ont la même origine Git. Comparez leur contenu avant de choisir la copie à garder.",
        GuidedFindingKind.Installers => "Une fois l’application installée, son fichier d’installation est souvent inutile.",
        GuidedFindingKind.ManualTools => "Outils et archives conservés en dehors des dossiers de programmes de Windows.",
        GuidedFindingKind.PackageArchives => "Archives conservées par Conda après le téléchargement de paquets.",
        GuidedFindingKind.DockerDisk => "Ce disque virtuel contient vos images, conteneurs et données Docker.",
        GuidedFindingKind.Simulators => "Images système et téléphones virtuels téléchargés pour tester des applications.",
        GuidedFindingKind.TemporaryWork => "Dossiers de travail laissés par des programmes dans votre dossier temporaire.",
        _ => "Éléments repérés par les règles de nettoyage de StorageScope."
    };
}
