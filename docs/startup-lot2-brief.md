# Brief : Processus et ressources, lot Démarrage 2 (daemons derrière un cadenas, consommation par service)

Branche `startup-daemons`, créée depuis `main` (0.6.0, `e28a6a1`). Cible : macOS 27.2.
Décision de Maxime du 3 décembre 2026 (demande Enba n° 1244) : les daemons se
coupent derrière un cadenas à déverrouiller, avec 1 mot de passe. Le cadenas se
referme après 5 minutes, au clic, ou à la fermeture du moniteur. Le helper privilégié
gagne 2 actions, couper et rétablir un daemon, et vérifie le jeton d'autorisation
avant d'agir.

## 1. Ce que l'existant impose

| Constat (code de la 0.6.0, ce Mac) | Conséquence |
|---|---|
| `launchctl disable system/<label>` répond `Operation not permitted` sans root (mesuré au lot 1). | Seul le helper, qui tourne en root, peut couper un daemon. |
| Le helper n'accepte que Multitool signé par l'équipe `UGUP3H993V` (`HelperIdentity.clientRequirement`). | Le jeton d'autorisation s'ajoute à ce contrôle, il ne le remplace pas : une app Multitool lancée par un autre compte ou un script ne coupe rien sans mot de passe. |
| 33 daemons tiers dans `/Library/LaunchDaemons`, dont Cylance (2), GlobalProtect, Sophos Connect (2), VMware (3). Les daemons d'app déclarés par `SMAppService` sont déjà listés (« submitted by smd »). | Les 2 sources gardent la même règle qu'au lot 1 : plist présent, `enable` puis `bootstrap`, daemon d'app, `enable` seul. |
| Le journal `startup-journal.json` connaît déjà le type `daemon`, et « Tout réactiver » l'ignore aujourd'hui. | Pas de nouveau fichier : les daemons coupés entrent dans le même journal. |
| La ligne dépliée n'a pas de consommation, alors que le brief du lot 1 la prévoyait. | Ce lot l'ajoute, pour tous les types, pas seulement les daemons. |
| Le moniteur échantillonne les processus toutes les 2 s tant que sa fenêtre est ouverte, quel que soit l'onglet. `ProcessRow` n'a pas le PID parent. | La consommation se calcule depuis ces échantillons, sans lecture de plus. Il faut ajouter le PID parent à `ProcessRow`. |
| Sans helper, les compteurs des processus de root sont refusés (`hasUsage = false`). | Sans helper, la consommation d'un daemon s'affiche « illisible sans le helper ». Sans helper, le cadenas n'apparaît pas non plus. |

À mesurer en premier, avant le reste du code, avec le helper v3 installé (il faut le
mot de passe de Maxime une fois) et un daemon de test (`/bin/sleep`, retiré ensuite) :

1. `launchctl disable system/<label>` puis `bootout system/<label>` lancés par le helper
   arrêtent-ils le daemon, et `enable` puis `bootstrap system <plist>` le relancent-ils
   sans redémarrer ?
2. Un daemon d'app déclaré par `SMAppService` (exemple : le helper de NordVPN s'il est
   de ce type) reste-t-il coupé après un redémarrage ?
3. Le droit inscrit par le helper (voir 3.2) : la fenêtre de mot de passe affiche-t-elle
   le texte de Multitool, l'inscription passe-t-elle en root, y compris pour modifier un
   droit existant, et le helper refuse-t-il le jeton dans 3 cas : après 300 s, après
   `AuthorizationFree` avec destruction des droits, après un `kill -9` de l'app ?
4. Cylance : que répond `bootout` sur un agent qui se protège lui-même ? Mesure en
   lecture seule ou avec annulation immédiate, à faire seulement avec l'accord de Maxime.

## 2. Périmètre

Dans le lot :

- le cadenas de l'onglet Démarrage : déverrouiller par la fenêtre standard de macOS,
  refermer au clic, après 5 minutes ou à la fermeture du moniteur ;
- couper et rétablir un daemon tiers (plist dans `/Library/LaunchDaemons` ou daemon
  d'app), avec le même journal et la même confirmation qu'au lot 1 pour les agents de
  sécurité et les éléments gérés par MDM ;
- « Tout réactiver » rétablit aussi les daemons, après déverrouillage ;
- la consommation par service dans la ligne dépliée, pour tout élément qui tourne ;
- le helper passe au protocole v3.

Hors lot : les services Apple (toujours cachés et sans action), les éléments
d'arrière-plan sans tâche launchd, les actions sur les processus (quitter, forcer),
l'historique de consommation sur disque.

## 3. Conception

### 3.1 Le cadenas (Authorization Services)

- Un droit propre à Multitool, `com.mmengual.multitool.startup.daemons`, inscrit dans la
  base d'autorisations de macOS par le helper au démarrage s'il n'y est pas encore. Le
  helper étant root, l'inscription ne demande rien à Maxime. Règle du droit : un
  administrateur s'authentifie, validité 300 s, non partagé avec les autres apps
  (`timeout = 300`, `shared = false`), texte de la fenêtre : « Multitool veut modifier
  les services lancés au démarrage ».
- Déverrouiller : l'app demande ce droit avec interaction (`AuthorizationCopyRights`).
  macOS affiche sa fenêtre de mot de passe, Multitool ne voit jamais le mot de passe.
  L'app garde la référence d'autorisation et en tire le jeton de 32 octets
  (`AuthorizationMakeExternalForm`) qu'elle joint à chaque action.
- Refermer : au clic sur le cadenas, à la fermeture du moniteur, ou 5 minutes après
  le déverrouillage, l'app détruit les droits (`AuthorizationFree` avec
  `kAuthorizationFlagDestroyRights`). Le décompte ne repart pas à chaque action.
- Garde-fou indépendant de l'app : la règle du droit expire à 300 s côté macOS. Même si
  l'app oubliait de refermer, le helper refuserait le jeton.

### 3.2 Helper, protocole v3

Corrigé le 3 décembre 2026 après la relecture du plan (constats 1 à 11).

2 méthodes ajoutées à `MonitorHelperProtocol` (signatures en 3.6). Le client ne
transmet que le label, le jeton et, pour rétablir, s'il faut relancer le daemon. Aucun
chemin ne vient de l'app : le helper retrouve lui-même le plist et le programme.

Avant d'agir, le helper vérifie dans cet ordre et refuse au premier échec, avec un
message en français :

1. le jeton : exactement 32 octets (`kAuthorizationExternalFormLength`), puis
   `AuthorizationCreateFromExternalForm` et `AuthorizationCopyRights` sur le seul droit
   de Multitool, avec `extendRights` et sans `interactionAllowed`. Tout autre statut que
   le succès est un refus ;
2. le label : expression ASCII ancrée `^[A-Za-z0-9._-]{1,255}$`, pas de préfixe
   `com.apple.`, pas le label du helper lui-même (le couper casserait le cadenas et la
   lecture complète) ;
3. le daemon est retrouvé par le helper, dans cet ordre :
   - un plist de `/Library/LaunchDaemons` dont le `Label` est ce label, lu après `lstat` :
     pas de lien symbolique, propriétaire root, ni le groupe ni les autres ne peuvent
     l'écrire ;
   - sinon `launchctl print system/<label>`, qui doit le dire déclaré par
     `SMAppService` (daemon d'app chargé) ;
   - sinon, pour rétablir un daemon d'app déjà coupé, que `launchctl` ne connaît plus,
     un enregistrement de type daemon dans `sfltool dumpbtm` pour ce label, dont
     l'éditeur n'est pas Apple. `print-disabled` ne suffit pas : il rendrait
     réactivables des services Apple coupés par défaut, comme `com.openssh.sshd` ;
4. le programme, tiré du plist, de `launchctl print` ou de l'enregistrement BTM, jamais
   de l'app : ni dans `/System`, `/usr` hors `/usr/local`, `/bin` ou `/sbin`, ni conforme
   à l'exigence de signature `anchor apple` (qui ne vise qu'Apple, contrairement à
   `anchor apple generic`). Cela arrête aussi les services Apple sous un autre préfixe,
   comme `org.cups.cupsd`.

Actions, toujours par `/bin/launchctl` avec des arguments fixés par le helper :

- couper : `disable system/<label>`, puis `bootout system/<label>` s'il est chargé
  (délai 25 s, comme pour les agents) ;
- rétablir : `enable system/<label>`, puis `bootstrap system <plist>` seulement si
  l'app le demande (`bootstrap = true`, calculé depuis le journal comme pour les agents),
  qu'un plist existe et que le daemon n'est pas chargé. Daemon d'app : `enable` seul.

Aucun fichier n'est écrit, déplacé ou supprimé. Chaque action appelle `Activity.touch()`
et est notée dans le journal système (`Logger`, catégorie `Helper`) avec le label et le
résultat. `protocolVersion` passe à 3, le redémarrage du helper après mise à jour reste
celui d'aujourd'hui.

Le droit : au démarrage, avant `listener.resume()`, le helper lit le droit avec
`AuthorizationRightGet`. S'il manque ou diffère, il l'inscrit avec `AuthorizationRightSet`
et une référence d'autorisation qu'il crée lui-même, puis journalise le statut. La règle
est un dictionnaire explicite, jamais une règle nommée de macOS, qui ignorerait le délai
et le partage voulus : `class = user`, `group = admin`, `authenticate-user = true`,
`shared = false`, `timeout = 300`, `allow-root = false` (sinon le helper root obtiendrait
le droit sans mot de passe), `session-owner = false`, `version = 1`, et le texte de la
fenêtre en `default-prompt`.

Risque résiduel, accepté : une app Multitool compromise qui tient un jeton valide peut
couper un agent de sécurité ou un daemon imposé par le MDM. La confirmation qui nomme le
risque n'existe que dans l'app.

### 3.3 App : actions et journal

- `StartupAction` pour un daemon tiers : `.disable` ou `.enable` quand le helper est
  autorisé, sinon `.none("Demande le helper privilégié, à installer dans Réglages.")`.
- Bouton d'un daemon, cadenas fermé : un clic propose de déverrouiller (même fenêtre de
  mot de passe), puis enchaîne l'action. Cadenas ouvert : l'action part directement.
- Journal : même entrée qu'un agent, type `daemon`, état d'avant « chargé » ou
  « non chargé ». L'entrée est écrite avant l'appel au helper et retirée seulement si
  le helper répond `ok = false`. Un délai dépassé ou une connexion perdue la laissent :
  un daemon coupé sans réponse reste ainsi rattrapable par « Tout réactiver ». Rien
  n'est coupé quand le journal est illisible, comme pour les agents.
- « Tout réactiver » : s'il y a des daemons dans le journal et que le cadenas est fermé,
  il le déverrouille d'abord. Si Maxime annule, les agents et les éléments d'ouverture
  de session sont remis, et un message dit quels daemons restent coupés.
- Agents de sécurité et éléments gérés par MDM : même confirmation qui nomme le risque
  qu'au lot 1.

### 3.4 Consommation par service

- Dans la ligne dépliée de tout élément qui tourne : processeur (% d'un cœur), mémoire,
  énergie (W), disque (lecture et écriture par seconde), réseau.
- Périmètre d'un service : le processus dont launchd donne le PID, plus ses descendants
  (un daemon qui lance des sous-processus les paie). Le nombre de processus comptés est
  affiché.
- Source : les échantillons du moniteur (toutes les 2 s), auxquels on ajoute le PID
  parent. Pas de lecture supplémentaire.
- Élément à l'arrêt : « À l'arrêt ». Processus de root sans helper : « Illisible sans
  le helper privilégié ».

### 3.5 Interface

- En tête de l'onglet Démarrage, à droite des filtres : le cadenas, fermé
  (« Déverrouiller pour modifier les daemons ») ou ouvert (« Se referme dans 4:12 »).
  Absent quand le helper n'est pas autorisé, avec une ligne qui renvoie à son installation.
- Lignes de daemon : bouton Désactiver ou Réactiver, comme les agents.
- Ligne dépliée : un bloc Consommation sous les détails actuels.

### 3.6 Interfaces (écrites avant le code)

`Sources/MultitoolShared/HelperProtocol.swift` :

```swift
// MonitorHelperProtocol, ajouts
func disableDaemon(_ label: String, authorization: Data, reply: @escaping (Bool, String) -> Void)
func enableDaemon(_ label: String, bootstrap: Bool, authorization: Data, reply: @escaping (Bool, String) -> Void)
// HelperIdentity
public static let protocolVersion = 3
public static let daemonsRight = "com.mmengual.multitool.startup.daemons"
```

`reply(ok, message)` : `ok` dit si l'interrupteur launchd a changé (`disable` ou
`enable` réussi). `message` est vide si tout s'est fait, sinon il porte en français
l'erreur (`ok = false`) ou l'avertissement (`ok = true`, par exemple arrêt non
confirmé). L'inscription du droit est décrite en 3.2.

`Sources/Multitool/Monitor/HelperClient.swift` :

```swift
nonisolated func ensureRunning() async -> Bool          // identity en v3, 3 s au plus, sinon attend le redémarrage du helper (5 s)
nonisolated func disableDaemon(label: String, authorization: Data) async -> (ok: Bool, message: String)
nonisolated func enableDaemon(label: String, bootstrap: Bool, authorization: Data) async -> (ok: Bool, message: String)
```

Délai de 40 s pour les 2 actions, `(false, "Le helper privilégié n'a pas répondu.")`
au-delà ou sans connexion.

`Sources/Multitool/Startup/StartupLock.swift` :

```swift
@MainActor final class StartupLock: ObservableObject {
    static let shared: StartupLock
    @Published private(set) var unlockedUntil: Date?   // nil = fermé
    var isUnlocked: Bool
    func unlock() async -> Bool   // false si annulé ou refusé, sans message
    func lock()                   // détruit les droits, idempotent
    func token() -> Data?         // forme externe, nil si fermé
}
```

`unlock()` appelle d'abord `HelperClient.ensureRunning()` (le droit doit être inscrit
avant la demande), puis `AuthorizationCopyRights` hors du fil principal. Fermeture
automatique 300 s après le déverrouillage. `MonitorWindowController.windowWillClose`
appelle `lock()`.

`Sources/Multitool/Monitor/ResourceMonitor.swift` : `ProcessRow` gagne `let ppid: Int32`.

`Sources/Multitool/Startup/StartupUsage.swift` :

```swift
struct ServiceUsage: Equatable {
    var cpu: Double, memory: UInt64, energy: Double
    var diskRead: Double, diskWrite: Double, netIn: Double, netOut: Double
    var processCount: Int
    var unreadable: Int      // processus du service dont macOS refuse les compteurs
}
enum StartupUsage {
    static func usage(rootPID: Int32, rows: [ProcessRow]) -> ServiceUsage?   // nil si le PID n'est pas dans rows
}
```

`StartupStore.enableAllFromJournal()` garde sa signature. Le moteur sépare le journal en
2 : les agents et les éléments d'ouverture de session sont remis comme aujourd'hui, puis,
s'il reste des daemons, il déverrouille (`StartupLock.unlock()`) et les rétablit un par
un. Si le cadenas reste fermé, `actionError` nomme les daemons restés coupés.

`StartupInventory.scan` gagne le paramètre `helperEnabled: Bool`. Un daemon tiers a
l'action `.disable` ou `.enable` si `helperEnabled`, sinon `.none("Demande le helper
privilégié, à installer dans Réglages, Autorisations.")`. Le helper de Multitool
lui-même a `.none("Service de Multitool.")`.

## 4. Découpage

| # | Tâche | Fichiers |
|---|---|---|
| 1 | Helper v3 : inscription du droit, vérification du jeton, 2 actions | `MultitoolShared/HelperProtocol.swift`, `MultitoolHelper/main.swift` |
| 2 | Mesures 1 à 4 | aucun, résultats dans ce brief |
| 3 | Cadenas côté app : référence d'autorisation, minuterie, fermeture du moniteur | `Startup/StartupLock.swift`, `Monitor/HelperClient.swift`, `UI/Monitor/MonitorWindow.swift` |
| 4 | Actions et journal des daemons, « Tout réactiver » | `Startup/StartupEngine.swift`, `Startup/StartupInventory.swift` |
| 5 | Consommation par service | `Monitor/ResourceMonitor.swift`, `Startup/StartupUsage.swift` |
| 6 | Interface : cadenas, boutons des daemons, bloc Consommation | `UI/Monitor/StartupView.swift` |
| 7 | README, feuille de route, version 0.7.0 | `README.md`, `docs/ROADMAP.md`, `VERSION` |

## 5. Essai à l'écran

1. Cadenas fermé : cliquer Désactiver sur le daemon de mise à jour de Microsoft
   (`com.microsoft.autoupdate.helper`) ouvre la fenêtre de mot de passe de macOS au nom
   de Multitool. Le mot de passe donné, le daemon s'arrête, le journal le note.
2. Dans les 5 minutes, réactiver ce daemon ne redemande rien. Il repart tout de suite.
3. Au-delà de 5 minutes, ou après un clic sur le cadenas, ou après fermeture et
   réouverture du moniteur, l'action redemande le mot de passe.
4. Annuler la fenêtre de mot de passe : rien n'est coupé, aucun message d'erreur.
5. Cylance : la confirmation qui nomme le risque s'affiche avant la fenêtre de mot de
   passe. Annuler.
6. Ligne dépliée de Docker (`com.docker.vmnetd`) ou de Zoom : processeur, mémoire et
   nombre de processus s'affichent et bougent toutes les 2 s.
7. Sans helper : pas de cadenas, une ligne explique pourquoi, la consommation des
   daemons dit « Illisible sans le helper privilégié ».

## 6. Questions à trancher par Maxime

1. Bouton d'un daemon cadenas fermé : déverrouiller puis agir dans la foulée (proposé),
   ou bouton grisé tant que le cadenas n'est pas ouvert ?
2. Version : publier la 0.7.0 à la fin du lot après l'essai à l'écran (proposé), ou
   comme la 0.6.0, sans essai ?

## 7. Après la relecture de sécurité du helper (3 décembre 2026)

Corrigé : label déclaré sous `/System/Library` refusé quelle que soit la source (un
enregistrement `SMAppService` d'un autre programme pouvait sinon faire réactiver
`com.openssh.sshd`), règle du droit comparée clé à clé et relue à chaque action
(macOS laisse tout processus créer un droit qui n'existe pas encore), état relu après
un `launchctl` sans réponse et entrée du journal gardée côté app, budget du helper
ramené à 33 s, pas de sortie du helper pendant une action.

Laissé, mineur : les replis LaunchServices ne contrôlent qu'une copie de l'app quand
plusieurs portent le même identifiant.

À vérifier au premier essai : `security authorizationdb read
com.mmengual.multitool.startup.daemons`. Le helper accepte dans la règle inscrite une
clé en plus de la nôtre si elle vaut `false` ou `0`, ou si c'est `tries`, faute d'avoir
pu lire ce que macOS y ajoute lui-même.
