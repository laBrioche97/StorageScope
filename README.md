# StorageScope

**StorageScope 3.9.0** montre ce qui occupe l’espace de votre disque sur **Mac et Windows**. L’analyse se fait sur l’appareil, sans télémétrie. Les deux applications natives utilisent SwiftUI et AppKit sur Mac, WPF sur Windows.

## Se repérer dans StorageScope

- **Applications et jeux** affiche la taille, l’emplacement et la méthode de désinstallation de l’élément sélectionné. Dans une petite fenêtre, ouvrez **Détails** pour consulter ces informations.
- **Vue d’ensemble** réunit la capacité du disque, la répartition des fichiers identifiés et les fichiers les plus volumineux. Ouvrez **Catégories** pour comparer les totaux et examiner les fichiers d’un groupe.
- **Explorateur** affiche les dossiers en liste ou en bulles proportionnelles à leur taille. Le bouton en haut à gauche masque ou affiche la barre latérale.
- **Nettoyage conseillé** détaille les suggestions. Vous choisissez les éléments à examiner avant de confirmer leur déplacement vers la Corbeille.

Utilisez **⌘ F** sur Mac ou **Ctrl + F** sur Windows pour rejoindre la recherche de la section affichée. Les filtres de taille vont de 10 Mo à 10 Go.

## Installer StorageScope 3

Ouvrez [Téléchargements](https://labrioche.tech/telechargements#storagescope) depuis un ordinateur compatible et choisissez **Télécharger StorageScope**.

- **Windows 10 version 2004 ou ultérieure et Windows 11, x64 ou ARM64**. Lancez `StorageScope-Windows-Setup-DEVELOPMENT.exe`. L’installateur choisit l’architecture native et inclut .NET. SmartScreen peut afficher un avertissement en l’absence de signature Authenticode.
- **macOS 14 ou version ultérieure sur Apple Silicon**. Ouvrez `StorageScope-macOS-arm64-DEVELOPMENT.pkg`. Le paquet installe le logiciel dans Applications. La version de test est signée ad hoc, sans certificat Developer ID ni notarisation Apple. Une autorisation individuelle dans Réglages Système → Confidentialité et sécurité peut être nécessaire pour le paquet puis le premier lancement. Gardez Gatekeeper activé. L’accès complet au disque reste une permission distincte.

Depuis Windows 3.0 ou 3.1, installez cette version manuellement. À partir de la version 3.2, StorageScope vérifie le manifeste signé et le paquet avant de procéder à la mise à jour. Sur Mac, Sparkle authentifie les mises à jour avec une clé Ed25519 dédiée. **Plus tard** conserve la version actuelle. Le démarrage, l’analyse et le nettoyage fonctionnent hors ligne, sans compte.

## Sur Mac : réactivité et diagnostics

La désinstallation distingue permissions macOS et protection système. Le parcours et les réglages nécessaires sont expliqués dans [les autorisations Mac](MACOS_PERMISSIONS.md).

Les tailles sont mesurées en arrière-plan indépendamment de l’analyse globale, avec deux installations simultanées au maximum. Les liens ne sont pas suivis et les emplacements cloud sont exclus. Les tailles inconnues, partielles et réellement nulles restent distinctes ; les blocs alloués APFS ne constituent pas une promesse de gain après suppression.

Les logos des lignes visibles utilisent un cache de session limité à 64 Mio supplémentaires, partagé lors des actualisations. Les tris sont préparés hors du thread d’interface. Le retour au premier plan conserve les dossiers en cache si les stockages n’ont pas changé.

Le menu **Plus** permet d’ouvrir et d’exporter `~/Library/Application Support/StorageScope/Diagnostics/StorageScope-crashes.log` : rotation à 2 Mio, cinq sauvegardes, version et étapes, exceptions Objective-C lorsque disponibles. Les arrêts natifs sont signalés par un marqueur de session au lancement suivant ; leur code de sortie peut rester inconnu. Les rapports natifs complets de macOS restent consultables dans Console. Aucun rapport ni fichier personnel n’est envoyé automatiquement.

## Nettoyer et désinstaller

La version Windows 3.2.1 garde l’énumération et le classement de l’analyse en arrière-plan et charge les résultats par lots. Les compteurs progressent pendant le parcours, les étapes finales sont indiquées et l’annulation ne publie pas de résultat périmé.

Les filtres et recherches sont indépendants par section ; le tri commence par les éléments les plus volumineux. Les catégories montrent leurs 500 plus gros fichiers et les totaux de l’analyse. Les tailles d’installations sont calculées dès l’inventaire : déclarées, mesurées, partielles ou indisponibles. Les logos locaux sont prioritaires, puis un cache du CDN officiel Steam est utilisé pour les identifiants Steam connus. Une icône neutre reste affichée sans source fiable. Le clic droit permet notamment d’ouvrir, de révéler l’emplacement, de consulter les propriétés et de préparer le nettoyage ou la désinstallation officielle.

Le parcours est **Analyser → Choisir → Vérifier → Nettoyer**. Les fichiers personnels restent décochés. Les caches reconnus sont expliqués ; une confirmation précède leur mise à la Corbeille. Le bilan distingue les réussites, les éléments bloqués et l'espace récupérable après vidage.

Les bibliothèques Steam/Epic et les désinstalleurs enregistrés de GOG, EA, Ubisoft et Battle.net sont inventoriés localement sous Windows ; les paquets Xbox/Microsoft Store utilisent l'API Windows. Sur Mac, Steam, Epic et les installations Battle.net reconnues complètent les bundles d'applications ordinaires. Une action externe obligatoire est annoncée ; aucune suppression directe de dossier ne remplace un moteur officiel indisponible.

StorageScope ne retire pas les sauvegardes par défaut. Les options du désinstalleur officiel doivent aussi être vérifiées. Après une désinstallation Steam confirmée, les caches de shaders portant l'identifiant exact du jeu peuvent être proposés séparément ; les sauvegardes, mods et Workshop restent conservés. Les résidus sans attribution fiable ne sont pas supprimés.

Les chemins système, données sensibles, liens/jonctions et emplacements cloud sont protégés. L'identité est revérifiée avant l'action ; l'historique reste local dans `LocalAppData/StorageScope/History` sur Windows et `~/Library/Application Support/StorageScope/History` sur Mac.

Sous Windows, le menu **⋯** ouvre ou exporte les diagnostics locaux : `%LOCALAPPDATA%\StorageScope\Diagnostics\StorageScope-crashes.log`, avec cinq sauvegardes tournantes à environ 2 Mo. Exceptions et arrêts anormaux sont enregistrés sans transmission automatique. Le moteur de corbeille est isolé ; un résultat incertain n’est jamais réessayé automatiquement.

La signature du manifeste de mise à jour n’est pas une signature Authenticode Windows. Les différents modes de publication et leurs garanties sont décrits dans [DISTRIBUTION.md](DISTRIBUTION.md).

## Ouvrir et lancer dans Xcode

Prérequis : macOS 14 ou ultérieur, un Mac Apple Silicon ou Intel, et une installation complète récente de Xcode.

1. Ouvrir `Package.swift` avec Xcode (`File > Open`).
2. Sélectionner le scheme **StorageScope** et la destination **My Mac**.
3. Compiler avec `⌘B`, puis lancer avec `⌘R`.
4. Pour les tests, sélectionner le scheme **StorageCoreTests** et l’exécuter. Cette cible autonome ne dépend ni d’Internet ni d’un framework tiers.

En ligne de commande avec une installation Xcode complète :

```sh
swift build
swift run StorageCoreTests
swift run StorageScope
```

Avec les seuls outils en ligne de commande d’Apple, le SDK macOS 27 ne fournit pas les macros SwiftUI. Utilisez alors le SDK 26 installé à côté :

```sh
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
```

### Construire une véritable application macOS

La commande `swift run` lance un exécutable de développement qui n’apparaît pas toujours correctement dans les permissions TCC de macOS. Pour créer un bundle installable et sélectionnable dans **Accès complet au disque** :

```sh
chmod +x scripts/build-app.sh
./scripts/build-app.sh
```

Le résultat est créé dans `dist/StorageScope.app`. Vous pouvez ensuite utiliser `scripts/install-app.sh` ou glisser manuellement l’application dans `/Applications`.

Par défaut, le script compile uniquement pour l’architecture du Mac courant. Pour reproduire le bundle Apple Silicon des releases GitHub :

```sh
STORAGESCOPE_ARCHITECTURES=arm64 ./scripts/build-app.sh
lipo -archs dist/StorageScope.app/Contents/MacOS/StorageScope
```

La dernière commande doit afficher `arm64 x86_64` (l’ordre peut varier). Le script refuse la release si une architecture manque et génère le dSYM correspondant dans `dist/StorageScope.app.dSYM`.

Le script d’installation local vérifie la signature existante et conserve les attributs, notamment la quarantaine. Un échec de copie restaure l’application précédente :

```sh
chmod +x scripts/install-app.sh
sudo ./scripts/install-app.sh
```

**Réglages Système → Confidentialité et sécurité → Accès complet au disque → + → Applications → StorageScope**

Activez StorageScope, quittez-la complètement avec `⌘Q`, puis relancez-la. Le bundle utilise l’identifiant stable `com.labrioche.StorageScope`. Par défaut il est signé localement de manière ad hoc ; après une reconstruction, macOS peut exceptionnellement demander de retirer puis d’ajouter de nouveau l’autorisation. Une identité Apple Development peut être utilisée avec `STORAGESCOPE_SIGNING_IDENTITY`.

Le toolchain Command Line Tools utilisé pendant le développement est une version Swift 6.4 préliminaire dont le moteur `swiftbuild` échoue à initialiser un manifeste. La validation locale a donc utilisé temporairement `--build-system native`; ce contournement n’est normalement pas nécessaire avec Xcode.

## Fonctions de la version macOS

- scan asynchrone et annulable, sans blocage de l’interface ;
- résultats progressifs publiés par lots ;
- barre de progression linéaire avec débit, durée, compteurs et estimation issue du scan précédent ;
- fichiers cachés inclus lorsque macOS autorise leur lecture ;
- liens symboliques jamais suivis et comptabilisés comme ignorés ;
- frontières de volume respectées (`/Volumes` et la vue APFS `/System/Volumes` ne sont pas parcourus lors du scan de `/`) ;
- tailles logique et allouée distinctes ;
- Top fichiers, Top dossiers et exploration par breadcrumb ;
- recherche par nom, extension ou chemin ;
- filtres de taille et catégories conservatrices ;
- sélection multiple native dans `Table` (`⌘`/`⇧`) ;
- affichage dans Finder, ouverture, copie du chemin et Quick Look ;
- déplacement vers la Corbeille avec confirmation et mise à jour des parents ;
- protection explicite de `/System`, `/bin`, `/sbin`, `/usr`, `/private` et de zones Apple sensibles ;
- signalement des refus d’accès, éléments ignorés et chemins concernés ;
- cache compact du dernier scan ;
- vue de l’écart entre espace utilisé par le volume et fichiers identifiés.
- suggestions conservatrices : anciens installateurs, DerivedData Xcode, caches d’outils, caches tiers volumineux, anciens `node_modules`, diagnostics et Corbeille ;

## Nouveautés 2.0

- explorateur depuis la racine en grille proportionnelle ou liste, avec fil d’Ariane et navigation dans tous les enfants d’un dossier ;
- index SQLite séparé par volume : tous les dossiers sont indexés, tandis que les fichiers sont lus seulement dans le dossier ouvert ;
- 14 catégories calculées sur l’ensemble des fichiers accessibles, avec héritage des bundles `.app`, photothèques et machines virtuelles ;
- grille de catégories cliquable, distincte des zones système, snapshots et données inaccessibles ;
- calcul animé et annulable du nettoyage conseillé ;
- recherche approfondie facultative des doublons par taille, échantillons puis SHA-256 ;
- inventaire des applications et désinstallation prudente par `CFBundleIdentifier` ;
- préflight inode/volume avant déplacement, résultats partiels et protection TOCTOU ;
- inventaire de la Corbeille et vidage définitif séparé exigeant une double confirmation et la saisie de `VIDER` ;
- séparation explicite entre espace disponible, espace récupérable dans la Corbeille et gain réellement mesuré ;
- cache et titre strictement liés au volume sélectionné.

## Comment les tailles sont calculées

Le chemin rapide du scanner demande à `URLResourceValues` :

- `fileSize` pour la **taille logique**, c’est-à-dire la longueur vue par une application ;
- `fileAllocatedSize` pour la **taille allouée**, c’est-à-dire les blocs actuellement attribués par le système de fichiers.

Les propriétés `totalFileSize` et `totalFileAllocatedSize` ne sont volontairement jamais demandées pendant l’énumération des dossiers : certains fournisseurs peuvent alors recalculer récursivement leur contenu, ce qui transforme un scan unique en milliers de sous-scans. Les totaux de dossiers sont calculés par notre propre agrégateur.

Le classement principal utilise `allocatedSize`. Un fichier sparse logique de 100 Go dont seulement 5 Go ont des blocs alloués est donc classé autour de 5 Go, tout en affichant 100 Go dans la colonne logique. Quand macOS ne fournit pas la taille allouée, le scanner retombe prudemment sur la taille logique.

Les tailles de dossiers ne viennent pas d’une catégorie macOS : `DirectoryAggregator` additionne chaque fichier dans son parent direct, puis effectue une réduction bottom-up unique à la fin. Cette architecture est en O(fichiers + dossiers), au lieu de remonter tous les ancêtres après chaque fichier. Les dossiers imbriqués peuvent chacun afficher leur total, mais l’application ne les additionne pas entre eux pour estimer l’espace global.

## Performance et progression

La progression légère est séparée des résultats :

- heartbeat toutes les ~150 ms, sans reconstruction de l’arbre ;
- résumé vivant borné des catégories et des enfants de la racine environ une fois par seconde ;
- aucune reconstruction complète des dossiers dans la boucle de parcours, y compris lors d’une annulation ;
- index de navigation complet construit une seule fois pendant la phase « Finalisation » ;
- heaps bornés en O(log n) pour les plus gros fichiers et enfants ;
- aucune création de `Set` de métadonnées dans la boucle ;
- tâche explicitement lancée en priorité `userInitiated`.

Un pourcentage exact exigerait de parcourir le disque une première fois uniquement pour compter les éléments, doublant le coût. La première analyse affiche donc une vraie barre d’activité indéterminée. À partir de la seconde analyse du même volume, l’application affiche une estimation fondée sur le nombre d’éléments du scan précédent, plafonnée à 99 % jusqu’à la fin et explicitement présentée comme une estimation.

Le benchmark inclus crée 5 000 fichiers temporaires. Lors de la dernière validation, il atteint environ **7 500 fichiers/s**. Le débit réel varie selon les permissions, iCloud/File Provider, la latence du disque et la structure des dossiers.

## Nettoyage guidé sous Windows

Dans **Nettoyage conseillé**, cliquez sur **Calculer le nettoyage**. StorageScope utilise la dernière analyse du disque ou en démarre une. La carte répartit les dossiers par usage. Ouvrez une ligne pour voir ses huit plus gros dossiers. Les tailles logiques peuvent différer de l’espace réellement occupé, notamment avec les fichiers compressés.

Les suggestions expliquent les conséquences d’un déplacement et les moyens de récupérer l’élément. Les copies de projets Git restent protégées. Les disques Docker et les émulateurs Android se gèrent avec leurs outils respectifs. Pour Conda, seules les archives téléchargées sont proposées, les dossiers extraits pouvant être partagés entre plusieurs environnements.

Rien n’est sélectionné au départ. **Vérifier la sélection** rassemble les suggestions et les fichiers reconnus, sans compter deux fois le contenu d’un dossier. StorageScope vérifie leur identité, leurs protections et les fichiers ouverts avant de les confier à la Corbeille Windows. Le bilan mesure l’espace libre avant et après. Le vidage de la Corbeille exige une confirmation distincte.

Les tailles des dossiers sont enregistrées par volume dans `%LOCALAPPDATA%\StorageScope\ExplorerIndex`. Au redémarrage, l’explorateur réaffiche cette carte pendant la vérification du disque. Pendant la session, les changements signalés par Windows sont regroupés et répercutés dans les dossiers parents. Si le suivi est incomplet, relancez l’analyse. Les autorisations de nettoyage ne sont jamais restaurées à partir de cet index.

## Nettoyage guidé (Mac)

La page **Nettoyage conseillé** répond à deux questions, après une analyse du disque : *qu’est-ce qui remplit mon Mac ?* et *qu’est-ce que je peux retirer sans perdre de travail ?*

1. **Ce qui remplit votre Mac** range chaque dossier dans un seul groupe (macOS, applications, données, outils, projets, fichiers, travail temporaire, caches). Leur somme est égale à l’espace occupé ; la part que macOS ne laisse pas lire est annoncée à part.
2. **Ce que vous pouvez récupérer** liste des éléments précis. « Détails » dit ce que c’est, ce que vous perdriez, comment le retrouver, et montre les vérifications faites.
3. **Vérifier et supprimer…** revérifie chaque élément, demande confirmation, le met à la Corbeille, puis affiche l’espace libre avant et après.

| Élément proposé | Vérifications particulières |
| --- | --- |
| Résultats de compilation (`build`, `.build`, `node_modules`, `.next`, `target`…) | rien n’y est suivi par Git ; les produits finis (DMG, ZIP…) sont signalés |
| Copies d’un même projet | bloquées si un travail n’est pas envoyé en ligne ou pas enregistré, et pour la copie la plus récente |
| Installateurs téléchargés | à partir de 50 Mo |
| Outils installés à la main dans `/opt` et `/usr/local` | commandes et réglages du Terminal qui en dépendent |
| Paquets gardés par Anaconda | seuls les octets non partagés avec Python installé sont comptés |
| Disque de Docker et simulateurs d’iPhone | proposés seulement si Docker ou Xcode n’est plus installé ; les simulateurs se retirent avec une commande d’Apple à copier |
| Dossiers de `/private/tmp` | bloqués s’ils ont servi depuis moins d’un jour |

Règles communes : à partir de 200 Mo sauf indication, rien n’est coché d’avance, un élément utilisé par un programme ouvert est bloqué, tout comme ce qui est synchronisé avec un cloud. Pour un outil appartenant à l’administrateur, macOS affiche sa propre fenêtre de mot de passe : StorageScope ne le voit pas.

Ces vérifications sont faites sur le Mac, sans réseau ni programme externe. L’état Git est lu directement dans les fichiers du projet. « Envoyé en ligne » signifie : d’après la dernière synchronisation connue de ce dossier.

Les dossiers restés seulement dans iCloud ne prennent pas de place ici : l’analyse les affiche sans jamais les télécharger.

## Suggestions de nettoyage

`CleanupAnalyzer` observe le flux complet en une passe ; il ne travaille pas seulement sur le Top 2 000. Les règles v1 sont des allowlists explicites et aucune donnée personnelle arbitraire n’est qualifiée d’inutile.

- DMG, PKG et ISO de plus de 30 jours dans `~/Downloads` ;
- enfants DerivedData Xcode anciens et volumineux ;
- caches npm, pnpm, pip, Homebrew, Yarn, Gradle, CocoaPods et SwiftPM reconnus ;
- caches d’applications tierces volumineux, en inspection uniquement ;
- anciens dossiers `node_modules`, en inspection uniquement ;
- anciens rapports `.ips`, `.crash` et `.hang` ;
- anciennes archives et données d’appareils Xcode, gros téléchargements anciens et sauvegardes iOS, en inspection uniquement ;
- taille de la Corbeille, sans action irréversible.

Mail, Messages, Safari, Photos, Containers, Application Support, documents, bureaux, images, sauvegardes, VMs et applications ne sont jamais des candidats automatiques. Les suggestions n’ont pas de bouton « Tout nettoyer » : elles expliquent le risque et permettent d’examiner chaque élément dans Finder ou dans l’explorateur de stockage.

APFS ajoute des nuances impossibles à résoudre par une simple énumération : clones, compression, snapshots, purgeable et partage de blocs. Une taille allouée n’est donc pas nécessairement une mesure de blocs *uniques*. L’interface sépare volontairement :

- **espace utilisé par le volume** ;
- **fichiers identifiés par le scan** ;
- **non attribué / système / snapshots / inaccessible**.

## Permissions et Accès complet au disque

macOS protège notamment certaines données de Mail, Messages, Safari, Photos, sauvegardes mobiles, conteneurs et bibliothèques. Le scanner continue lorsqu’un accès échoue et ne prétend jamais avoir analysé 100 % du disque.

Pour améliorer la couverture :

1. ouvrir **Réglages Système > Confidentialité et sécurité > Accès complet au disque** ;
2. ajouter et activer StorageScope (ou Xcode/Terminal pendant le développement) ;
3. quitter puis relancer l’application ;
4. relancer l’analyse.

Le bouton **Accès complet au disque** tente d’ouvrir directement cette section. macOS peut néanmoins ouvrir la page Confidentialité générale selon sa version.

Même avec cet accès, SIP, le volume système scellé et d’autres protections du système restent en vigueur. StorageScope ne les contourne jamais.

## Choix de sandboxing

Le MVP est destiné à une distribution directe et n’active pas l’App Sandbox. Un binaire sandboxé ne peut pas parcourir arbitrairement `/` : il serait limité aux emplacements choisis par l’utilisateur via des security-scoped bookmarks, ce qui contredit l’objectif d’analyse globale.

Ce choix ne donne aucun privilège administrateur : TCC, Full Disk Access, permissions Unix, SIP et le volume système en lecture seule continuent de s’appliquer. L’application ne demande pas de mot de passe, n’exécute pas de shell, ne contacte aucun serveur et utilise uniquement les API Foundation/AppKit.

Pour une distribution Mac App Store, il faudrait concevoir un mode sandbox séparé fondé sur des dossiers explicitement sélectionnés, avec une couverture nécessairement réduite.

## Sécurité de suppression

- Aucune suppression automatique ou définitive.
- Toute action met à la Corbeille, avec `FileManager.trashItem` ou, pour une application ou un outil appartenant à l’administrateur, par une demande au Finder.
- Le nettoyage guidé n’autorise que des emplacements exacts : un dossier direct de `/private/tmp`, un outil direct de `/opt` ou `/usr/local`, le disque de Docker, un projet ou un installateur du compte. L’identité du fichier est revérifiée juste avant.
- Une confirmation indique le nombre d’éléments et l’espace potentiellement récupérable après vidage de la Corbeille.
- Les chemins système critiques sont non sélectionnables pour la suppression.
- Les tailles des parents et les listes sont recalculées immédiatement après succès.
- SIP et la partition système ne sont jamais modifiés.

Les badges sont des indications conservatrices, pas une promesse qu’un fichier est inutile. Un document personnel reste marqué comme personnel, et un cache est seulement « sûr à examiner ».

## Architecture

```text
Sources/
├── StorageCore/
│   ├── FileSystemItem.swift       modèles et progression
│   ├── StorageScanner.swift       énumération asynchrone et batching
│   ├── DirectoryAggregator.swift  agrégation bottom-up
│   ├── DirectoryIndexStore.swift  index SQLite distinct par volume
│   ├── DirectoryBrowserService.swift navigation exhaustive à la demande
│   ├── CategoryAccumulator.swift  catégories exactes sur le flux complet
│   ├── TopItemHeap.swift          tops bornés en O(log n)
│   ├── CleanupAnalyzer.swift      suggestions en une passe
│   ├── GuidedCleanupAnalyzer.swift éléments expliqués et vérifiés un par un
│   ├── GuidedItemRemover.swift    plan revérifié, puis Corbeille ou Finder
│   ├── StorageMap.swift           répartition du disque sans double compte
│   ├── GitRepositoryInspector.swift lecture seule de l’état d’un projet
│   ├── OpenFileInspector.swift    programmes qui utilisent un dossier
│   ├── CloudPlaceholders.swift    aucun téléchargement pendant l’analyse
│   ├── DuplicateAnalysisService.swift doublons taille/échantillon/SHA-256
│   ├── ApplicationUninstall.swift désinstallation par identifiant de bundle
│   ├── SelectionNormalizer.swift  anti-double-comptage parent/enfant
│   ├── FileTypeClassifier.swift   catégories et niveaux de sécurité
│   ├── StorageService.swift       volumes montés
│   ├── TrashService.swift         préflight, Corbeille et vidage confirmé
│   └── ScanCache.swift            cache JSON compact
└── StorageScope/
    ├── StorageScopeApp.swift
    ├── AppModel.swift             état UI isolé sur MainActor
    ├── ContentView.swift
    ├── ExplorerView.swift
    ├── CategoriesView.swift
    ├── CleanupView.swift
    ├── ApplicationsView.swift
    ├── EmptyTrashView.swift
    └── PermissionView.swift
Tests/StorageCoreTests/main.swift   validations autonomes
Windows/StorageScope.Windows/       application native Windows WPF/.NET 10
```

Le scanner tourne dans une tâche `userInitiated`, respecte `Task` cancellation et communique par `AsyncStream`. Les événements légers de progression sont isolés dans `ScanStatus`, afin de ne pas invalider la Table SwiftUI. L’état applicatif ne change que depuis `AppModel`, isolé sur `MainActor`. Le flux conserve au plus cinq événements récents.

Pour contenir la mémoire, seuls les 2 000 plus gros fichiers sont publiés dans la vue globale. Tous les résumés de dossiers sont écrits en une transaction dans un index SQLite par volume. L’explorateur énumère ensuite les enfants directs par lots, sans limite silencieuse de 250, et fusionne les tailles indexées des sous-dossiers. Le cache de résultats reste une photographie potentiellement périmée et chaque action destructive revalide l’identité réelle du fichier.

## Validation effectuée

La cible `StorageCoreTests` crée des dossiers temporaires, y compris pour l’historique et les index : elle n’écrit jamais dans les données de l’application installée. Elle vérifie :

- l’agrégation logique/allouée dans plusieurs parents ;
- le classement et la limite d’enfants ;
- la classification et la protection système ;
- la découverte de fichiers normaux et cachés ;
- le non-suivi d’un symlink en boucle ;
- l’aller-retour du cache JSON ;
- l’isolation de deux caches par identifiant de volume ;
- la normalisation des sélections parent/enfant ;
- les règles de nettoyage et leurs zones interdites ;
- l’invariant exact des catégories et leur ordre de priorité ;
- une navigation SQLite exhaustive dans un dossier de plus de 250 enfants ;
- le treemap proportionnel, déterministe, sans chevauchement, y compris avec des tailles nulles ;
- le préflight d’identité avant Corbeille ;
- les identifiants Darwin `st_dev` à bit haut et un scan de régression sur `/dev` ;
- les protections du dossier personnel et la validation stricte des identifiants de bundle ;
- les doublons confirmés par SHA-256 ;
- un seuil minimal de débit sur 5 000 fichiers temporaires.

La compilation Swift 6 stricte et les vingt-quatre validations passent localement.

## Licence

Aucune licence open source n’est accordée pour le moment. Sauf mention contraire, le code et les ressources de ce dépôt restent protégés par le droit d’auteur et tous les droits sont réservés à `laBrioche97`.

## Limites connues du MVP

- La première progression est volontairement indéterminée ; les suivantes sont des estimations basées sur le dernier scan.
- Les anciennes analyses sont indicatives et ne remplacent jamais une nouvelle analyse.
- Le cache compact ne garantit pas un drill-down complet hors ligne dans tous les petits dossiers.
- Les catégories sont heuristiques ; le scan de fichiers reste la source de vérité.
- La mesure APFS ne peut pas attribuer exactement les snapshots ou les blocs clonés à un fichier unique.
- Un volume réseau, externe ou Time Machine n’est analysé que si l’utilisateur le choisit explicitement.

## Analyse persistante sur Mac (3.7)

L’analyse complète écrit les métadonnées de tous les fichiers et dossiers admissibles dans une base SQLite locale, sous `~/Library/Application Support/StorageScope/DirectoryIndexes`. Aucun contenu de fichier n’est copié. Les récapitulatifs et caches en mémoire restent bornés ; l’arborescence persistante ne se limite pas aux plus gros fichiers.

Au lancement, StorageScope restaure l’index et reprend le journal FSEvents de chaque volume. Les modifications sont préparées hors interface et publiées avec leur curseur dans une transaction. Une analyse interrompue conserve la génération complète précédente. Les emplacements refusés restent partiels et les modifications non confirmées sont conservées pour une nouvelle tentative ; un journal manquant ou remplacé demande une nouvelle analyse complète. La coche « À jour » décrit la dernière vérification des changements connus sur le stockage sélectionné, sans promettre l’accès aux dossiers interdits par macOS. Entre deux enregistrements, une pause proportionnelle à leur durée (deux minutes au plus) garde l’application légère : un changement récent peut donc apparaître avec ce délai sur un disque très rempli.

Le groupe APFS système/données est parcouru sans doubler `/System/Volumes/Data`. Les autres stockages sont indexés séparément. Les fichiers cloud sont interrogés par leurs métadonnées sans demander leur téléchargement. Les propres bases et caches de StorageScope sont exclus pour éviter des actualisations sans fin. Fermer StorageScope arrête les flux ; aucun service permanent n’est installé.

Les gestes horizontaux de navigation suivent les réglages macOS ; le défilement des listes conserve la priorité lorsqu’elles peuvent encore défiler horizontalement. Les raccourcis ⌘[ et ⌘] et les boutons Précédent/Suivant utilisent le même historique. La validation automatisée exerce un clic souris réel et le retour clavier ; les sensations et gestes d’un trackpad physique nécessitent aussi un contrôle manuel sur Mac.

La validation des performances distingue la première analyse complète, qui écrit désormais chaque fichier dans SQLite, des reprises du journal. La comparaison avec 3.5.1 garde des égalités strictes sur fichiers, catégories, octets et exclusions ; elle mesure explicitement le coût supplémentaire de persistance (budget maximal de 25 %), puis exige des reprises sans changement et avec un seul fichier modifié nettement plus rapides qu’un nouveau scan. Les temps et écarts sont exportés dans les preuves CI. Le budget de navigation en cache reste inférieur à 50 ms au 95e percentile. Après cette nouvelle référence fonctionnelle, les versions suivantes devront comparer des analyses avec la même persistance.


### Mise à la corbeille des données tierces et accès à la corbeille

Depuis 3.7.1, une sélection manuelle d’un élément tiers dans `~/Library/Application Support`, par exemple `TabNine`, peut être examinée dans l’explorateur. Une autorisation distincte impose la confirmation des conséquences sur les réglages, modèles et données locales. Ces éléments restent exclus du nettoyage automatique ; les bibliothèques Apple, données sensibles, jeux gérés, cloud, liens et fichiers de l’index StorageScope conservent leurs protections. Un ancien classement « système » du cache ne peut ni bloquer ce parcours précis ni autoriser une suppression ailleurs.

La corbeille conserve les entrées dont la taille n’est que partielle ou indisponible. Un refus d’accès indique les réglages à vérifier ; StorageScope ne peut pas s’accorder lui-même l’Accès complet au disque. Le contenu est réactualisé au retour et peut toujours être examiné dans le Finder. Le vidage demande une seule confirmation liée aux identités de l’inventaire et ne prétend pas être complet lorsque certaines zones sont inaccessibles. Les essais destructifs de ces parcours sont limités à des données jetables sur les machines CI.


La publication exige aussi le bilan `desktop-validation-evidence`, produit uniquement après la réussite des compilations, tests Windows, validations Swift et trois essais du paquet Mac installé. Ce bilan lie le commit, la version, les résultats et l’empreinte exacte du paquet. La publication revérifie cette preuve téléchargée depuis le même run GitHub ; une preuve manquante, un résultat incomplet ou un paquet différent bloque la livraison, même lorsque les statuts REST des workflows sont en retard.


Les exécuteurs GitHub macOS 14 sont retirés le 2 novembre 2026, avec des interruptions planifiées pendant leur fin de vie. La validation automatique utilise désormais macOS 15, 26 et 27 sur Apple Silicon. Le minimum du paquet, la cible de compilation et le contrôle de disponibilité des API restent macOS 14 ; aucune validation native du paquet courant sur macOS 14 n’est annoncée lorsqu’un tel exécuteur n’est pas disponible.
