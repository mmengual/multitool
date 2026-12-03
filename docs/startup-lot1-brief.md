# Brief : Processus et ressources, lot Démarrage 1 (inventaire et désactivation sans mot de passe)

Branche `startup-items`, créée depuis `main` (0.5.0, `f17d7e4`). Cible : macOS 27.2.
Décisions de Maxime du 3 décembre 2026 (demandes Enba n° 1229 à 1231) :

- premier lot = inventaire complet et désactivation de tout ce qui se coupe sans
  mot de passe, la désactivation des daemons vient au lot suivant ;
- les services Apple sont cachés par défaut, tout le reste est désactivable ;
- le moniteur et les réglages font apparaître Multitool dans le Dock (fait, voir 6).

Question encore ouverte (n° 1230, révision 2) : une confirmation avant de couper un
agent de sécurité ou un élément imposé par le MDM. Ce brief suppose « oui ».

## 1. Ce que les mesures imposent

| Mesure (3 décembre 2026, ce Mac) | Conséquence |
|---|---|
| 4 agents utilisateur, 12 agents globaux, 34 daemons, 12 éléments d'ouverture de session, 159 services chargés dans le domaine `gui/501`. | Une liste à filtres, groupée par éditeur, pas une liste à plat. |
| `launchctl disable gui/501/<label>` passe sans mot de passe, `launchctl enable` le défait. `launchctl disable system/<label>` répond `Operation not permitted`. | Les agents (utilisateur et globaux, car tous 2 tournent dans le domaine `gui/501`) se coupent sans mot de passe. Les daemons non. |
| `launchctl print-disabled gui/501` rend les services coupés, par exemple iStat Menus et ClearVPN. | L'état « désactivé » se lit sans droits, y compris pour ce qui a été coupé hors de Multitool. |
| `sfltool dumpbtm` ne rend rien sans root : arrêté au bout de 20 s. La feuille de route le disait lisible le 15 novembre. | La liste des éléments d'arrière-plan (interrupteurs « Autoriser en arrière-plan », éléments gérés par MDM) passe par le helper privilégié, qui reste en lecture seule. |
| Les éléments d'ouverture de session se lisent par System Events (12 sur ce Mac). | Multitool demande la permission Automatisation pour System Events, une fois, au premier usage de la vue. |
| Ce Mac porte des agents d'entreprise : Cylance, GlobalProtect, VMware Workspace ONE. | Badge « Sécurité » ou « Géré par MDM » et confirmation qui nomme le risque. |

Mesuré le 3 décembre 2026 sur un agent de test (`/bin/sleep`, retiré ensuite) :

| Mesure | Conséquence |
|---|---|
| `disable` puis `bootout` arrête le processus. `bootstrap` d'un service désactivé échoue (erreur 5, `Input/output error`). | Réactiver = `enable` d'abord, puis `bootstrap`. |
| `enable` puis `bootstrap` relance l'agent tout de suite, sans fermer la session. | La réactivation est immédiate pour un agent à plist. |
| Un agent déclaré par `SMAppService` se voit dans `launchctl print gui/501/<label>` : `type = Submitted`, `managed_by = com.apple.xpc.ServiceManagement`, `parent bundle identifier` donne l'app. Il n'a pas de plist sur disque. | L'app d'origine se retrouve sans le helper. Réactiver = `enable` seul. |

Encore à mesurer : la mesure 1 ci-dessous, à l'essai à l'écran (il faut fermer la
session), et la mesure 3 à l'intégration, avec le nouveau helper installé.

À mesurer en premier, avant le reste du code :

1. un agent déclaré par une app avec `SMAppService` (exemple : l'aide de lancement de
   Raycast) : `launchctl disable` suffit-il, ou macOS le relance-t-il à la connexion
   suivante ? Que montre alors Réglages Système ?
2. réactiver un agent à plist : `launchctl enable` puis `launchctl bootstrap gui/501
   <plist>` le relance-t-il sans redémarrer la session ?
3. `sfltool dumpbtm` lancé par le helper root : durée et format sur macOS 27.2.

## 2. Périmètre

Dans le lot :

- l'onglet Démarrage dans la fenêtre du moniteur, à côté de Diagnostic ;
- l'inventaire : agents utilisateur, agents globaux, agents et daemons embarqués
  dans les apps, daemons, éléments d'ouverture de session, éléments d'arrière-plan ;
- pour chaque élément : nom lisible, icône, éditeur, binaire, état, PID, relances,
  dernier code de sortie, consommation, date d'installation, orphelin ou non ;
- désactiver et réactiver les agents, retirer et remettre un élément d'ouverture de
  session, avec un journal ;
- afficher le binaire ou le plist dans le Finder, ouvrir le plist ;
- le helper privilégié lit les éléments d'arrière-plan (protocole v2, lecture seule).

Hors lot : désactiver un daemon (lot Démarrage 2, avec le mot de passe), les actions
sur les processus, l'historique sur disque.

## 3. Conception

### 3.1 Sources

| Type | Source | Domaine launchd | Action dans ce lot |
|---|---|---|---|
| Agent utilisateur | `~/Library/LaunchAgents/*.plist` | `gui/501` | désactiver, réactiver |
| Agent global | `/Library/LaunchAgents/*.plist` | `gui/501` | désactiver, réactiver (pour cet utilisateur) |
| Agent d'app | `*.app/Contents/Library/LaunchAgents`, déclaré par `SMAppService` | `gui/501` | désactiver, réactiver (mesure 1) |
| Daemon | `/Library/LaunchDaemons/*.plist` et daemons d'app | `system` | lecture seule |
| Ouverture de session | System Events, `login items` | aucun | retirer, remettre |
| Arrière-plan (BTM) | `sfltool dumpbtm` par le helper | selon l'élément | sert à enrichir les autres types |
| Apple | `/System/Library/Launch*`, signataire Apple | `gui/501`, `system` | caché par défaut, aucune action |

L'état vient de `launchctl print gui/501` (label, PID, statut), de `launchctl
print-disabled gui/501` et `system`, et, pour les seuls éléments tiers affichés,
de `launchctl print gui/501/<label>` (relances, dernier code de sortie). Tous les
appels se font hors du fil principal, au plus 1 lecture complète toutes les 10 s
tant que l'onglet est ouvert, et à la demande par un bouton Actualiser.

### 3.2 Nom lisible et éditeur

Dans l'ordre, comme prévu par la feuille de route :

1. l'app qui contient l'exécutable (`ExecutableCatalog`, déjà écrit) ;
2. l'app nommée par l'élément BTM (« parent ») ;
3. un dictionnaire livré avec Multitool (`com.google.keystone.agent` devient
   « Mise à jour Google ») ;
4. le label, nettoyé (préfixe inversé retiré, mots séparés).

L'éditeur est le signataire du binaire (`ExecutableCatalog.signer`), sinon le
développeur nommé par BTM, sinon « Inconnu ».

Orphelin : le binaire désigné par `Program` ou `ProgramArguments[0]` n'existe plus.

### 3.3 Actions et journal

- Désactiver un agent : `launchctl disable gui/501/<label>`, puis `launchctl bootout
  gui/501/<label>` s'il est chargé. Aucun fichier modifié, déplacé ou supprimé.
- Réactiver : `launchctl enable`, puis `launchctl bootstrap gui/501 <plist>` quand le
  plist existe (mesure 2).
- Retirer un élément d'ouverture de session : System Events, après avoir noté son
  chemin et son option « masqué » dans le journal. Le remettre le recrée à l'identique.
- Journal `~/Library/Application Support/Multitool/startup-journal.json` : date,
  type, label ou chemin, état d'avant. La vue montre « coupé par Multitool » et
  propose de tout réactiver.
- Agent de sécurité connu (liste livrée : Cylance, GlobalProtect, Workspace ONE,
  Sophos, CrowdStrike, SentinelOne, Jamf, Intune) ou élément BTM géré par MDM :
  badge, puis confirmation qui nomme le risque (conformité du poste, VPN, remise en
  route par le MDM). Sous réserve de la réponse à la demande n° 1230.

### 3.4 Interface

- En haut de la fenêtre du moniteur, 2 onglets : Diagnostic (la vue actuelle) et
  Démarrage.
- Filtres : Tous, En cours, Désactivés, Orphelins, Coupés par Multitool. Case
  « Montrer les services Apple ».
- Liste groupée par éditeur. Une ligne : icône, nom, type, état, bouton
  Désactiver ou Réactiver. Ligne dépliée : binaire, plist, label, PID, relances,
  dernier code de sortie, consommation, date d'installation, boutons Finder et plist.
- Daemons : bouton absent, mention « demande le mot de passe, au lot suivant ».

### 3.5 Helper, protocole v2

Une méthode `backgroundItems(reply:)` qui lance `/usr/bin/sfltool dumpbtm` avec un
délai maximal de 10 s et rend le texte brut. L'analyse se fait dans l'app. Le helper
ne prend aucun argument de l'app et n'écrit rien. `protocolVersion` passe à 2, le
mécanisme de redémarrage après mise à jour reste celui d'aujourd'hui.

## 4. Découpage

| # | Tâche | Fichiers |
|---|---|---|
| 1 | Mesures 1 à 3 | aucun, résultats dans ce brief |
| 2 | Helper v2 et analyse de `dumpbtm` | `MultitoolShared/HelperProtocol.swift`, `MultitoolHelper/main.swift`, `Monitor/BackgroundItems.swift` |
| 3 | Inventaire launchd, état, nom lisible, dictionnaire | `Startup/StartupInventory.swift`, `Startup/StartupLabels.swift` |
| 4 | Actions, journal, éléments d'ouverture de session | `Startup/StartupActions.swift` |
| 5 | Onglet Démarrage | `UI/Monitor/StartupView.swift`, `UI/Monitor/MonitorWindow.swift` |
| 6 | README, feuille de route, version | `README.md`, `docs/ROADMAP.md`, `VERSION` |

## 5. Essai à l'écran

1. L'onglet Démarrage liste les 4 agents utilisateur, les 12 agents globaux et les
   12 éléments d'ouverture de session, sans services Apple.
2. iStat Menus et ClearVPN apparaissent désactivés, sans être notés comme coupés par
   Multitool.
3. Couper puis remettre l'agent de nettoyage de Steam (`com.valvesoftware.steamclean`) :
   état, journal, `launchctl print-disabled` concordent.
4. Couper une aide de lancement déclarée par `SMAppService`, fermer la session, la
   rouvrir : elle ne se relance pas. La réactiver.
5. Cliquer Désactiver sur Cylance : la confirmation s'affiche. Annuler.
6. Sans helper : la vue marche, et un bandeau dit ce qui manque (éléments
   d'arrière-plan, consommation des processus root).

## 6. Dock (fait sur la branche)

`Core/DockPresence.swift` : à l'ouverture du moniteur ou des réglages, l'app passe
en `.regular` (icône dans le Dock et dans ⌘Tab, ses menus dans la barre) et prend
le focus. Elle revient en `.accessory` à la fermeture de la dernière de ces 2
fenêtres. L'app n'a pas de fichier `.icns` : l'icône du Dock est dessinée au
lancement, le symbole de la barre des menus sur le fond Orbe, dans l'accent de
l'app. ⌘Q dans ces fenêtres quitte Multitool entier, comme le menu existant.
