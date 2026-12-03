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
3. Le droit enregistré par le helper (voir 3.1) : la fenêtre de mot de passe affiche-t-elle
   le texte de Multitool, et le jeton est-il refusé par le helper au-delà de 5 minutes ?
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

2 méthodes ajoutées à `MonitorHelperProtocol` :

```
disableDaemon(label:, authorization: Data, reply: (Bool, String) -> Void)
enableDaemon(label:, plistPath: String?, authorization: Data, reply: (Bool, String) -> Void)
```

Avant d'agir, le helper vérifie dans cet ordre et refuse au premier échec, avec un
message en français :

1. le jeton : `AuthorizationCreateFromExternalForm`, puis `AuthorizationCopyRights`
   sur le seul droit de Multitool, sans interaction ;
2. le label : lettres, chiffres, `.`, `-`, `_`, ni `com.apple.` ni le label du helper
   lui-même (couper le helper casserait le cadenas et la lecture complète) ;
3. le daemon existe : `launchctl print system/<label>` répond, ou un plist de
   `/Library/LaunchDaemons` porte ce label ;
4. pour `enableDaemon` avec un plist : le chemin réel est directement dans
   `/Library/LaunchDaemons`, le fichier appartient à root, son `Label` est le label demandé ;
5. le programme du daemon n'est ni dans `/System` ni signé par Apple.

Actions, toujours par `/bin/launchctl` avec des arguments fixés par le helper :

- couper : `disable system/<label>`, puis `bootout system/<label>` s'il est chargé
  (délai 25 s, comme pour les agents) ;
- rétablir : `enable system/<label>`, puis `bootstrap system <plist>` quand le plist
  existe et que le daemon n'est pas chargé. Daemon d'app : `enable` seul.

Aucun fichier n'est écrit, déplacé ou supprimé. Chaque action est notée dans le journal
système (`Logger`, catégorie `Helper`) avec le label et le résultat. `protocolVersion`
passe à 3, le redémarrage du helper après mise à jour reste celui d'aujourd'hui.

### 3.3 App : actions et journal

- `StartupAction` pour un daemon tiers : `.disable` ou `.enable` quand le helper est
  autorisé, sinon `.none("Demande le helper privilégié, à installer dans Réglages.")`.
- Bouton d'un daemon, cadenas fermé : un clic propose de déverrouiller (même fenêtre de
  mot de passe), puis enchaîne l'action. Cadenas ouvert : l'action part directement.
- Journal : même entrée qu'un agent, type `daemon`, état d'avant « chargé » ou
  « non chargé ». L'entrée est écrite dès que le helper confirme le `disable`.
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
