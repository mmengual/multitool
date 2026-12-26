# Multitool

Une app macOS de barre des menus qui regroupe les petits accessoires du quotidien,
pour éviter d'installer (et de payer) un outil par besoin.

Anciennement **StopChattering** : l'app ne faisait au départ que filtrer les doubles
frappes d'un clavier défectueux. Elle a grossi, d'où le changement de nom.

## Modules

| Module | État | Rôle |
|---|---|---|
| Presse-papiers | en place | Historique de ce qui est copié (texte, images, fichiers), panneau de recherche au raccourci ⇧⌘V, collage direct, éléments épinglés. |
| Chatter Blocker | en place | Filtre les doubles frappes d'un switch mécanique défectueux (seuil par touche, en ms). Se met en pause quand un jeu est au premier plan. |
| Window Mover | en place | Déplace ou redimensionne n'importe quelle fenêtre en maintenant des modificateurs et en glissant à la souris. |
| Inversion ⌘ / ⌥ | en place | Inverse Commande et Option clavier par clavier, en pilotant le réglage Touches de modification de macOS. |
| Partage | en place | Diffuse dans la fenêtre « Multitool — Scène », que Meet, Teams ou Zoom partagent comme une fenêtre, soit la fenêtre active parmi des apps choisies, soit une zone de l'écran. La zone peut être limitée aux fenêtres des apps cochées, les apps changent sans arrêter le partage, et la scène se réduit derrière les fenêtres avec une petite fenêtre témoin. |
| Processus et ressources | en cours | Moniteur : état du poste, consommateurs par app (processeur, mémoire, disque, réseau, énergie), anomalies expliquées, exécutables d'origine douteuse. Onglet Démarrage : tout ce qui se lance seul (agents, daemons, éléments d'ouverture de session), avec son éditeur, son binaire, son état et sa consommation. Les agents se coupent sans mot de passe, les daemons derrière un cadenas (1 mot de passe, refermé après 5 minutes). |
| Anti-veille | en cours | Un interrupteur garde le Mac éveillé et l'écran allumé, sans verrouillage par inactivité, pour laisser tourner une tâche longue. Sur batterie, le Mac retrouve sa veille normale à 20 %, et l'anti-veille reprend au retour du secteur. Capot fermé, le Mac dort encore (lot 2). |
| Barre des menus | en cours | Module désactivé par défaut. Chaque app à icône a 2 interrupteurs : « Barre cachée » retire son icône de la barre, sans vide, et la range dans une bande ouverte par un chevron ; « Masquée » la retire aussi de la bande. Un clic dans la bande fait revenir l'icône le temps de s'en servir. Passe par les interrupteurs par app de macOS 27. |
| Captures d'écran | en cours | Captures plein écran et de zone, galerie par date, annotations (rectangle, ellipse, flèche, texte), enregistrement animé d'une zone, lu en boucle dans la galerie, monté (rognures, passages retirés, vitesse) sans toucher à l'original et exporté en MP4 ou en GIF. Module désactivé par défaut. |

Le détail des modules prévus et l'ordre de réalisation sont dans
[docs/ROADMAP.md](docs/ROADMAP.md).

## Utilisation

- **Icône de la barre des menus** : accès rapide, un interrupteur par module.
- **Réglages** (⌘, ou « Ouvrir les réglages ») : une fenêtre avec une page par module.
- **Presse-papiers** : ⇧⌘V ouvre l'historique par-dessus l'app en cours. ↩ colle,
  ⌥↩ colle en texte brut, ⌘1 à ⌘9 collent l'un des 9 premiers éléments, ⌘P épingle,
  ⌘⌫ supprime, esc ferme. Le raccourci se change dans les réglages.
- **Captures d'écran** : ⇧⌘3 capture l'écran, ⇧⌘4 une zone, ⇧⌘2 ouvre la galerie. Chaque
  capture ouvre la fenêtre, où ⌘C copie et ferme, esc ferme, ⌘S enregistre un fichier,
  ⌘P épingle, ⌘⌫ supprime. L'aperçu s'annote : `V` pointeur, `R` rectangle, `O` ellipse,
  `A` flèche (l'outil par défaut), `T` texte, avec 6 couleurs et 3 épaisseurs dans la barre
  d'outils. Le pointeur sélectionne, déplace et redimensionne une forme, un double clic
  rouvre un texte. ⌫ supprime la forme sélectionnée, ⌘Z et ⇧⌘Z annulent et rétablissent,
  esc désélectionne puis ferme. Dans un texte, ↩ valide, ⇧↩ va à la ligne, esc annule.
  ⌘C, ⌘S et le glisser donnent l'image annotée. L'original n'est jamais modifié :
  « Revenir à l'original » retire les annotations.
- **Animés** : ⇧⌘5 enregistre une zone, entourée d'un cadre rouge qui n'apparaît pas dans
  l'animé. Le même raccourci ou l'icône rouge de la barre des menus, qui affiche le temps
  écoulé, arrête l'enregistrement, et l'arrêt est automatique à 10 minutes. L'animé entre
  dans la galerie avec sa durée et y tourne en boucle : Espace met en pause et relance.
  Le module est désactivé par défaut, car macOS tient ces raccourcis tant qu'ils ne sont
  pas libérés dans Réglages Système. Multitool prévient dans sa page de réglages et
  n'écrit pas dans les raccourcis de macOS. Demande l'autorisation **Enregistrement de
  l'écran**.
- **Montage d'un animé** : sous le lecteur, la bande de montage montre tout
  l'enregistrement en vignettes. Ses 2 poignées rognent le début et la fin. Un glisser
  dans la bande choisit un passage, que « Retirer le passage » ou ⌫ retire, et un clic
  place la lecture. Les parties retirées restent visibles, hachurées : un clic ou une
  sélection dessus active « Rétablir le passage ». La vitesse vaut 0,5×, 1×, 1,5×, 2× ou
  4× pour tout l'animé. ⌘Z et ⇧⌘Z annulent et rétablissent, « Réinitialiser » rend
  l'enregistrement. La ligne sous la bande affiche la durée montée sur la durée
  enregistrée, et la galerie la durée montée. L'original n'est jamais modifié : l'animé
  monté est rendu en tâche de fond, 1,5 seconde après le dernier changement.
- **Export d'un animé** : ⌘C copie le fichier MP4, qui se colle comme pièce jointe dans
  Teams ou dans le Finder. ⌘S propose MP4 ou GIF avec le poids avant l'export : exact
  pour le MP4, estimé pour le GIF (25, 12,5, 10 ou 5 images par seconde, 3 largeurs,
  60 secondes montées au plus). Une combinaison de largeur et d'images par seconde qui
  demanderait trop de mémoire à l'encodeur est grisée. ⌘C, ⌘S et le glisser donnent
  l'animé monté : ⌘C et ⌘S attendent la fin du rendu, le glisser est refusé tant qu'il
  n'est pas prêt. L'export GIF se suit dans la barre d'actions et s'annule.

## Construire et installer

```sh
./scripts/build-app.sh          # produit Multitool.app à la racine
rm -rf /Applications/Multitool.app && mv Multitool.app /Applications/
open /Applications/Multitool.app
```

La version vient du fichier `VERSION`, le numéro de build du nombre de commits.
L'app est signée avec le certificat Apple Development du poste : cette identité stable
garde l'autorisation Accessibilité d'une version à l'autre.

Au premier lancement, accorder la permission **Accessibilité** (Réglages Système →
Confidentialité et sécurité → Accessibilité). Le partage demande aussi
**Enregistrement de l'écran**. La page Autorisations des réglages montre l'état des deux.

Partage d'apps : « Partager des apps » ouvre une fenêtre de choix, une tuile par app qui
a une fenêtre. Un clic coche ou décoche, les apps cochées la dernière fois sont précochées,
↩ partage et esc annule. La scène, de taille fixe en 16:9 (1920 × 1080 pour une hauteur
maximale de 1080 px, 2560 × 1440 sinon), montre la fenêtre active de l'une des apps
choisies, où qu'elle soit à l'écran, entière, centrée et sans déformation sur fond noir.
Quand une app non choisie passe devant, la scène garde la dernière fenêtre, en direct. La
fenêtre montrée se ferme ou son app quitte : la scène passe à la fenêtre la plus en avant
des apps choisies, ou au noir, sans arrêter le partage. Les menus déroulants et les
info-bulles n'apparaissent pas. Sans la permission Accessibilité, l'image suit le passage
d'une app à l'autre, pas d'une fenêtre à l'autre dans la même app. Pendant le partage, le
volet et le popover nomment l'app montrée (« Firefox, parmi 3 apps »). « Apps » rouvre la
fenêtre de choix sur les apps du partage, et « Appliquer » change la liste sans arrêter le
partage. Si l'app montrée est décochée, la scène passe à la fenêtre la plus en avant des
apps restantes, ou au noir. Une app ajoutée et active est montrée tout de suite.

Partage de zone : « Partager une zone » ouvre le tracé sur l'écran sous le pointeur, et
c'est cet écran qui est capturé. La zone s'affiche dans la fenêtre « Multitool — Scène ».
Dans Meet, Teams ou Zoom, partager une fenêtre puis cliquer cette fenêtre dans le
sélecteur de macOS. « Garer la scène » la range au bord de l'écran avec 60 points
visibles, le partage continue. La page du module règle la cadence (15 ou 30 images par
seconde) et la hauteur maximale de l'image (1080 px, 1440 px ou celle de l'écran), qui
fixe la résolution reçue par les participants. Sa section « Apps partagées » commence
par l'interrupteur « Limiter aux apps cochées », éteint par défaut, puis liste les apps
qui ont une fenêtre. Allumé, la scène ne montre que les fenêtres des apps cochées, à leur
place, et le reste de la zone en noir : une app non cochée passée devant n'apparaît pas,
et l'image est entièrement noire si aucune app cochée n'a de fenêtre. Éteint, toute la
zone est partagée et la liste reste retenue. Le choix s'applique au partage en cours,
comme le lancement ou la fermeture d'une app cochée. Si la mise à jour de l'image échoue
interrupteur allumé, le partage s'arrête avec un message. Pendant un partage, le volet et
le popover montrent ce que l'image contient réellement (« Toute la zone », « 2 apps » ou
« Aucune app à montrer : image noire »).

Scène réduite, dans les 2 modes : « Réduire » envoie la scène derrière les autres
fenêtres, à sa taille et à sa place, et l'app de visio la partage toujours. Une petite
fenêtre témoin flottante, de 320 points de large et présente sur tous les bureaux, montre
ce que voient les participants. Elle se déplace à la souris et garde sa place d'un partage
à l'autre (le coin bas droit de l'écran de la scène par défaut). Un clic dessus ramène la
scène devant, sans activer Multitool. Elle n'entre ni dans l'image partagée ni dans les
captures d'écran. Quand Multitool redevient l'app active (popover, réglages), la scène
réduite est renvoyée derrière. « Montrer la scène » la ramène devant, « Garer la scène »
(volet) la range au bord de l'écran.

Sans ce certificat, le script signe en ad hoc : chaque build change alors d'empreinte,
et macOS peut garder une ancienne entrée Accessibilité qui bloque la nouvelle demande.
Dans ce cas, supprimer l'entrée Multitool de la liste puis relancer.

Options de développement, à passer au binaire
(`Multitool.app/Contents/MacOS/Multitool`) :

- `--settings <page>` ouvre les réglages sur une page (`general`, `permissions`,
  `updates`, `about`, `chatter`, `keyRemap`, `windowMover`, `regionShare`, `clipboard`, `screenshot`, `keepAwake`) ;
- `--clipboard` ouvre l'historique du presse-papiers ;
- `--captures` ouvre la fenêtre des captures, même module désactivé ;
- `--capture-full` prend une capture plein écran au lancement, puis ouvre la fenêtre dessus ;
- `--annotate-demo` ajoute une capture blanche fabriquée pour l'essai, l'annote d'une forme
  de chaque type et ouvre la fenêtre dessus. Elle ne touche à aucune autre capture et se
  supprime à la main après l'essai ;
- `--popover` ouvre le popover de la barre des menus ;
- `--keep-awake-demo` fait passer l'anti-veille par des alimentations simulées, sans écrire les
  réglages, et vérifie à chaque étape les demandes que macOS enregistre. Résultat au journal ;
- `--monitor` ouvre le moniteur ;
- `--monitor-startup` ouvre le moniteur sur l'onglet Démarrage ;
- `--stress-resize` redimensionne la fenêtre au premier plan 10 fois par seconde pendant 30 s ;
- `--snapshot <fichier.png>` dessine la fenêtre au premier plan dans un PNG au bout de 12 s,
  sans autorisation d'enregistrement de l'écran ;
- `--share-demo [--share-seconds n] [--share-screen i] [--share-fps n] [--share-max-height n]`
  partage la zone (100, 100, 640, 400) de l'écran principal (ou de l'écran `i`) au-dessus
  d'une mire animée, pendant n secondes (10 par défaut), après n secondes au repos. Écrit
  dans le journal les images reçues et posées, le temps processeur, la taille de l'image,
  puis gare la scène, change la configuration et vérifie les deux. Réduit ensuite la scène,
  change sa taille, la recouvre d'une fenêtre de la démo et écrit dans le dossier de
  `--share-images` (le dossier temporaire par défaut) la scène capturée seule
  (`reduite-recouverte.png`), la fenêtre témoin (`temoin.png`), l'écran sous la fenêtre
  témoin (`ecran-sous-temoin.png`), puis la zone avec la fenêtre témoin posée dessus
  (`zone-avec-temoin.png`, et `zone-avec-temoin-capturable.png` une fois la fenêtre
  témoin rendue capturable). Relève le rang de la scène autour d'une activation de
  Multitool, enchaîne montrer, garer et réduire, et finit sur une erreur simulée du flux.
  Les options de cadence et de hauteur remplacent les réglages le temps de l'essai, sans
  les écrire. Lecture :
  `log show --last 5m --predicate 'subsystem == "com.mmengual.multitool"' --info` ;
- `--share-demo --share-apps <bundle id,...> [--share-region x,y,w,h] [--share-images <dossier>]`
  partage la zone (points depuis le coin haut gauche de l'écran, celle de la démo par
  défaut) limitée à ces apps, mire gardée, et écrit l'image reçue dans `apps.png`. Ouvre
  ensuite une 2e mire et écrit `nouvelle-fenetre.png`. Puis, pendant le partage et par le
  même chemin que le volet : interrupteur éteint (`tout.png`), rallumé (`retour.png`),
  allumé sans app (`noir.png`), puis sans la mire (`noir-sans-mire.png`), dans le dossier
  indiqué (le dossier temporaire par défaut). Les mises à jour, les filtres posés et les
  images reçues autour de chaque changement vont au journal. Le choix des apps ne passe
  pas par les réglages ;
- `--share-demo --share-focus <bundle id,...> [--share-images <dossier>] [--share-close-test <app>[,<app>]]`
  dessine la fenêtre de choix hors écran, ces apps cochées (`choix-des-apps.png`), puis
  partage ces apps sans passer par elle ni par les réglages. Écrit l'image de la scène,
  telle qu'une app de visio la capture, sur la fenêtre de départ (`depart.png`), puis sur
  la fenêtre d'une 2e app de la liste posée par le chemin du suivi, sans activer cette app
  (`changement.png`). Demande ensuite une fenêtre d'une app hors liste, qui doit être
  refusée, appelle le suivi comme le ferait macOS pour une app choisie puis pour une app
  hors liste activées, et fait 4 allers-retours entre les 2 fenêtres. Avec
  `--share-close-test`, lance sans l'activer l'app d'essai indiquée (2 fenêtres, fermées
  sur notification distribuée), l'ajoute à la liste, montre sa fenêtre large
  (`fenetre-large.png`), la ferme (`apres-fermeture.png`), puis quitte l'app
  (`apres-quitter.png`). Une 2e app d'essai, montrée ensuite, quitte moins de 5 s après
  (`apres-quitter-2.png`). Relance ensuite la 1re app d'essai, l'ajoute à la liste, montre sa
  fenêtre (`retrait-avant.png`), la retire par le chemin de « Appliquer »
  (`retrait-apres.png`), puis demande une de ses fenêtres, qui doit être refusée. Rejoue
  le retrait suivi dans les 100 ms d'un signal de l'app retirée, d'une demande de sa
  fenêtre, d'une relance du flux et d'une mise à jour en cours de pose, et dessine la
  fenêtre de choix en mode « Apps » (`choix-des-apps-edition.png`). Réduit ensuite la scène
  comme `--share-demo` seul, sans la zone, puis arrête le partage fenêtre témoin ouverte.
  Après l'arrêt, envoie un signal tardif du suivi arrêté. L'état du flux, les délais et les
  images reçues autour de chaque changement vont au journal ;
- `--capture-share-test <dossier> [--share-focus <bundle id,...>] [--steal-activation]`
  lance une capture de zone par le chemin du raccourci sans partage, puis pendant un
  partage de la zone de la démo, puis pendant un partage de ces apps. À chaque fois, il
  écrit au journal l'activation de Multitool, la fenêtre clé, le rang du sélecteur dans la
  liste des fenêtres et la garde `busy`, poste un seul glisser de 320 × 180 points sur le
  sélecteur, remet le pointeur en place et écrit l'image dans le dossier, jamais dans la
  galerie. Le partage doit rester `sharing` et continuer de recevoir des images. Avec
  `--steal-activation`, une 2e copie du binaire prend l'activation entre l'ouverture du
  sélecteur et le glisser, comme une autre app ou un popover qui se ferme : c'est la preuve
  rejouable du correctif du premier clic sur le sélecteur (sans lui, le sélecteur reste
  affiché et aucune image ne sort).
  Le binaire partage la galerie et les réglages de l'app installée. Le lancer avec
  `CFFIXED_USER_HOME=<dossier temporaire>` isole la galerie, pas les réglages : il lit et
  écrit ceux de l'app installée (constaté le 27 décembre 2026) ;
- `--update-in-background` cherche une mise à jour sans fenêtre et l'installe à la fermeture.

Commandes traitées sans démarrer l'app (pas d'icône, pas de fenêtre) :

- `--menubar-dump` liste les icônes de la barre lues par l'Accessibilité et dit si
  l'indicateur du déroulé de macOS est présent ;
- `--startup-dump` imprime l'inventaire Démarrage, une ligne par élément tiers, sans le helper ;
- `--menubar-toggle` ouvre ou ferme le déroulé de macOS, imprime `toggle: ok` ou la cause
  de l'échec et sort en code 1 dans ce cas.

## Mises à jour

Multitool se met à jour avec [Sparkle](https://sparkle-project.org), depuis ce dépôt :

- l'appcast est `appcast.xml` sur la branche orpheline `releases`, lu via
  `https://raw.githubusercontent.com/mmengual/multitool/releases/appcast.xml` ;
- chaque version est une release GitHub `vX.Y.Z` dont l'asset est l'app zippée ;
- chaque archive est signée par une clé EdDSA. La clé privée est dans le trousseau
  (compte `multitool`), la clé publique dans `Resources/Sparkle/public-key.txt` et
  l'Info.plist. À sauvegarder une fois, hors dépôt :
  `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account multitool -x <fichier>`.

Publier une version :

```sh
echo 0.3.0 > VERSION && git commit -am "Version 0.3.0" && git push
scripts/release.sh                       # notes = commits depuis la dernière release
scripts/release.sh --notes "- Ajout de…" # ou notes explicites
```

Le script refuse un arbre modifié ou non poussé, construit, zippe, signe, crée la
release et ajoute la version en tête de l'appcast. Les copies installées la voient
à leur prochaine vérification (quotidienne, ou Réglages → Mises à jour).

Si le dépôt passe en privé, l'app a besoin d'un jeton de lecture : un token GitHub
*fine-grained* limité à ce dépôt, permission Contents en lecture seule, rangé dans
le trousseau. `build-app.sh` l'embarque alors dans l'Info.plist (`MTUpdateToken`),
et l'app ne le présente qu'à `raw.githubusercontent.com` et `api.github.com` :

```sh
security add-generic-password -U -s multitool-update-token -a github -w
```

## Interface : Orbe

L'interface suit [Orbe](https://claude.ai/artifact/KFb1xbo3Wy6JoP2htKS8Pw), la charte
commune des applications : thème `sombre`, densité `compacte`, accent **Lilas**.

- `UI/Orbe.swift` traduit les tokens d'Orbe en SwiftUI (couleurs, typographie,
  espacements, rayons, durées) et fournit les composants : `OrbeSection`,
  `OrbePanel`, `OrbeRow`, `OrbeSwitch`, `OrbeButtonStyle`, `OrbeSegmented`,
  `OrbeMenuPicker`, `OrbeBadge`, `OrbeKey`, `OrbeStat`, `OrbeMark`.
- Aucune couleur, taille ou rayon n'est écrit ailleurs : les vues passent par `Orbe`.
- L'accent se change en un seul endroit, `Orbe.appAccent`.
- Les polices Outfit, Manrope et JetBrains Mono (licence SIL OFL) sont dans
  `Resources/Fonts` et copiées dans l'app par le script de build. Lancé hors du
  bundle, le binaire retombe sur la police système.
- Écarts : les icônes sont des SF Symbols en graisse légère, pas le jeu d'icônes
  d'Orbe ; la flèche du popover garde la matière du système.

## Organisation du code

```
Sources/Multitool/
  App/             démarrage, icône de barre des menus, menu principal, logs
  Core/            réglages, raccourcis globaux, autorisations, ouverture de session
  UI/              Orbe, fenêtre de réglages, popover, une page par module (Panes/)
  Clipboard/       surveillance, stockage, panneau d'historique
  Screenshot/      capture ScreenCaptureKit, stockage, fenêtre des captures
  Updates/         Sparkle, accès au dépôt GitHub
  ChatterBlocker/  event tap clavier, statistiques, détection des jeux
  KeyRemap/        inversion ⌘ / ⌥ par le réglage macOS de chaque clavier
  WindowMover/     déplacement et redimensionnement des fenêtres
  RegionShare/     sélection de zone, capture ScreenCaptureKit, scène partagée
  Monitor/         échantillonnage, anomalies, service de lecture, nettop
  KeepAwake/       anti-veille : demandes à macOS, suivi de l'alimentation
  Startup/         inventaire Démarrage (launchd, ouverture de session, BTM), actions, journal
Sources/MultitoolShared/  protocole XPC et lecture des processus, communs à l'app et au service
Sources/MultitoolHelper/  service privilégié (daemon launchd) : lecture, couper et rétablir un daemon tiers
```

- Ajouter un module : un dossier, une entrée dans `SettingsCatalog`
  (`UI/SettingsWindow.swift`), une page dans `UI/Panes/`, une ligne dans le popover.
- Réglages : `UserDefaults`, domaine `com.mmengual.multitool`. Au premier lancement,
  ceux de `com.mmengual.stopchattering` sont repris.
- Historique du presse-papiers : `~/Library/Application Support/Multitool/Clipboard/`,
  lisible par le seul compte de l'utilisateur.
- Captures d'écran : `~/Library/Application Support/Multitool/Captures/`, un dossier par capture
  et un index. Elles restent sur le disque quand le module est coupé. Une capture annotée
  garde ses formes dans `edits.json` et l'image aplatie dans `rendered/`, sous le nom de
  la capture : c'est elle que donnent la copie, le glisser et l'export. Un animé monté
  garde son montage dans `montage.json` (début, fin, passages retirés et vitesse, en
  secondes de l'enregistrement) et le MP4 monté dans `rendered/`, avec
  `rendered/montage.json`, la copie du montage rendu : un rendu dont la copie diffère
  du montage est refait. « Réinitialiser » retire les 2. Le panneau d'export retient la
  largeur du GIF et ses images par seconde (réglages `screenshot.gifWidth` et
  `screenshot.gifFrameStep`, 0,08 seconde entre 2 images par défaut).
- Les événements clavier que Multitool envoie lui-même (le ⌘V du presse-papiers)
  portent une marque que les autres modules laissent passer (`SyntheticEvents`).
- Inversion ⌘ / ⌥ : Multitool écrit le réglage que macOS range sous
  `com.apple.keyboard.modifiermapping.<vendor>-<product>-0` (domaine global, hôte courant),
  puis le pousse au clavier branché pour qu'il prenne effet tout de suite. macOS
  le réapplique seul à chaque branchement. Pas d'interception : ça marche aussi dans
  les champs de mot de passe et sans l'autorisation Accessibilité.
- Moniteur, lecture complète : macOS refuse à un utilisateur les compteurs des processus
  de root. `MultitoolHelper` est un daemon déclaré dans
  `Contents/Library/LaunchDaemons` et enregistré par `SMAppService.daemon` : l'utilisateur
  l'autorise une fois (Réglages Système → Général → Ouverture et extensions). Il
  n'accepte que Multitool signé par l'équipe `UGUP3H993V`, et l'app ne parle qu'à
  un service signé de même (`MultitoolShared/HelperProtocol.swift`). Il s'arrête seul après
  5 minutes sans demande.
- Cadenas des daemons (`Startup/StartupLock.swift`) : le helper inscrit le droit
  `com.mmengual.multitool.startup.daemons` dans la base d'autorisations de macOS (admin,
  300 s, non partagé). L'app le demande par la fenêtre de mot de passe de macOS et joint
  sa forme externe à chaque action. Le helper ne coupe ou ne rétablit un daemon
  qu'avec ce jeton, jamais un service Apple ni lui-même, retrouve seul le plist et le
  programme, et ne touche aucun fichier (`launchctl disable`, `bootout`, `enable`,
  `bootstrap`). Détail et vérifications : `docs/startup-lot2-brief.md`, section 3.2. Après une mise à jour, l'app lui demande de quitter pour que
  launchd relance le nouveau binaire.
- Anti-veille : 2 demandes (*power assertions*) à macOS, le mécanisme de `caffeinate`, sans
  droits administrateur ni réglage modifié. macOS les lève seul si Multitool quitte ou
  plante. Elles se lisent avec `pmset -g assertions`. L'interrupteur est retenu d'un
  lancement à l'autre, pour qu'une mise à jour ne laisse pas le Mac s'endormir. L'icône de la
  barre des menus est pleine quand l'anti-veille est active.
- Réseau par processus : `nettop -L 1` relancé à chaque mesure (son mode continu occupe
  plus d'un cœur), seulement fenêtre ouverte.
- Gel de l'interface : `HangWatchdog` journalise toute pause du fil principal de plus
  d'une seconde (« main thread was blocked for … s »).
- Fil principal : le moteur du moniteur tourne en arrière-plan et ne doit appeler ni
  AppKit ni le serveur de fenêtres (`CGSession…`). Une connexion au serveur de fenêtres
  ouverte hors du fil principal a fait planter l'app (redimensionnement de l'icône de la
  barre des menus hors du fil principal).
- Logs : `log stream --predicate 'subsystem == "com.mmengual.multitool"'`.
