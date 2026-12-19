# Lucarne : guide en français

Lanceur macOS privé : apps, fichiers, calculs, commandes système, et l'IA de ton choix (Claude, Codex ou un modèle local).

    ./build.sh && open dist/Lucarne.app

| Touche | Effet |
|---|---|
| ⌥ Espace | Ouvrir / fermer (modifiable dans les réglages) |
| ⌘1 à ⌘9 | Filtrer : tout, apps, documents, images, dossiers, commandes, conversations, presse-papiers, Web. Ou taper `doc:`, `img:`, `app:`, `folder:`, `cmd:`, `conv:`, `clip:`, `web:` |
| ⌘↩ | Après une commande sur la sélection : coller la réponse à sa place |
| ⌘, | Réglages : raccourci, démarrage, presse-papiers, moteur Web, IA |
| ↩ / ⌘↩ | Action principale / secondaire |
| ⌘K | Toutes les actions de l'élément |
| ⇥ | Envoyer la saisie à Claude (champ vide : revenir à la conversation) |
| ⌘N, ⌘O, ⌘I, ⌘. | Nouvelle conversation, dossier de l'agent, données transmises, arrêter |
| ⌘↩ / ⌘⌫ | Autoriser / refuser une action de Claude |

## Données

- Le seul code réseau de l'app parle à Ollama sur cette machine (127.0.0.1). Deux choses sortent du Mac, sur action
  explicite : ce qui est envoyé à l'IA (par l'outil du fournisseur), et la recherche Web (ouverte dans le navigateur).
- L'index des fichiers et l'historique du presse-papiers (désactivé par défaut) restent en mémoire.
- Sur le disque : `~/Library/Application Support/Lucarne/usage.json` (habitudes, effaçable depuis l'app)
  et les conversations, conservées par Claude Code dans `~/.claude/projects`.
- **Question** : Claude n'a que la recherche Web et les fichiers joints.
- **Agent** : fichiers, commandes et Web, chaque action soumise à ton accord (`AccessPolicy`). Les accords durables
  ne valent que pour la conversation. Les fichiers de secrets (`.env`, clés…) sont bloqués en lecture ; une **commande**
  que tu autorises peut en revanche tout lire. Aucun connecteur (Drive, etc.) : utiliser Claude Code dans le terminal.
- **⌘I** liste tout ce qui a été transmis à Claude dans la conversation.
- Coupés : télémétrie, rapports d'erreur, mémoire automatique, identité et historique Git.
- Non désactivable dans Claude Code : e-mail et identifiants du compte, identifiant de l'appareil, dossier de travail, version de macOS, date.
- `claude` est fermé après 5 minutes sans échange ; le message suivant reprend la conversation.

## Fenêtres et texte sélectionné

Commandes « Fenêtre : … » (moitiés, quarts, tiers, centrer, agrandir, écran suivant, rétablir) et « Corriger / Reformuler / Traduire /
Résumer / Expliquer la sélection ». Elles exigent l'autorisation Accessibilité, demandée à la première utilisation.

- La sélection n'est lue qu'au lancement d'une de ces commandes. Les champs de mot de passe sont refusés.
- Si une app ne publie pas sa sélection, Lucarne fait ⌘C puis rend le presse-papiers.
- `sign.sh` signe l'app avec un certificat local, créé au premier build dans `~/Library/Application Support/Lucarne Signing`.
  macOS reconnaît l'app à ce certificat : l'autorisation et le lancement à l'ouverture de session survivent aux mises à jour.
  Il ne vaut que sur ce Mac ; distribuer l'app demanderait un compte Apple Developer.

## Spotlight et cache

Réglages > Général > « Désactiver Spotlight » donne ⌘ Espace à Lucarne et arrête l'index du disque interne (`mdutil`, mot de passe
administrateur). Rien n'est désinstallé. En contrepartie, la recherche dans le contenu des fichiers s'arrête, y compris dans Lucarne.

Spotlight revient avec le même réglage, avec « Rendre ⌘ Espace », ou tout seul environ 30 secondes après la suppression de l'app. Une app
supprimée ne pouvant plus agir, deux veilleurs launchd s'en chargent puis se retirent (`SpotlightGuard`) : `local.lucarne.shortcut-guard`
(raccourci, dans la session) et `local.lucarne.spotlight-guard` (index, dans `/Library/LaunchDaemons`). Les laisser actifs dans
Réglages Système > Général > Ouverture. Quitter Lucarne ne réactive pas Spotlight.

« Supprimer le cache » vide ce qui se recalcule : index des fichiers, icônes, listes de modèles. Habitudes, raccourcis, réglages et
conversations ne sont pas touchés.

## Agents

Choisir le dossier : « Ouvrir un dossier… » (⌘O), ou le déposer dans Lucarne. Au premier message, l'agent passe dans sa propre fenêtre
(Dock et ⌘Tab) et Lucarne redevient disponible ; plusieurs agents peuvent travailler en même temps. Le Dock signale une demande d'accord
ou la fin du travail. Fermer la fenêtre arrête l'agent.

Taper « / » propose les commandes. Lucarne réalise /copy, /usage, /skills, /model, /effort, /clear, /resume, /config et /help (toutes IA) ;
les autres (/compact, /context, /init, /code-review, compétences…) sont celles de Claude Code, en mode Agent.

Lancé par un programme, Claude Code applique les réglages d'un projet sans demander confiance : un dossier téléchargé pourrait exécuter un
programme ou rediriger la conversation. Lucarne coupe les hooks et ignore les réglages de projet à risque (`ProjectTrust`), sauf accord
explicite, à redonner si ces réglages changent.

Avant d'accepter une modification, tu vois les lignes retirées et ajoutées (`FileChange`) : jamais tronquées, et les caractères invisibles
ou trompeurs sont affichés en clair. ⌘K sur un fichier permet de le masquer des résultats, avec ou sans son dossier.

## Raccourcis, textes types et liens

⌘K > « Raccourci et alias… » sur une app, une commande ou un fichier lui donne une combinaison globale et un mot court. Les textes types
(`{date}`, `{heure}`, `{presse-papiers}`) et les liens rapides (`{q}` : ce qui est tapé après l'alias) se gèrent dans Réglages > Raccourcis.
Tout est dans `library.json`, à côté des autres données. ⌘Y, ou Espace quand le champ est vide, affiche l'aperçu. L'historique du
presse-papiers garde aussi les images, en mémoire seulement.

## Utilisation

Réglages > IA montre les limites du compte, demandées à Claude Code ou Codex sans envoyer de message, et ce que Lucarne a consommé.
Ce décompte est dans `~/Library/Application Support/Lucarne/ai-usage.json` : nombres par jour et par modèle, aucun contenu.

## Choisir son IA

Facultatif : sans IA, tout le reste fonctionne.

| | Claude | Codex | Ollama |
|---|---|---|---|
| Outil à installer | Claude Code | Codex CLI | Ollama et un modèle |
| Compte | Claude ou clé API | ChatGPT ou clé API | aucun |
| Question, fichiers joints | oui | oui (texte et PDF) | oui (texte et PDF) |
| Recherche Web | oui | Question, sans fichier joint | non |
| Agent | oui, accord à chaque action | oui, accord à chaque commande, isolé dans le dossier | non |
| Conversations passées dans la recherche | oui | non | non |

Codex est piloté par `codex app-server`, que OpenAI dit encore expérimental (testé avec la 0.179). Ses connecteurs, serveurs MCP,
extensions et statistiques sont coupés. Ses conversations restent dans `~/.codex`. Les modèles « cloud » d'Ollama sont écartés.

Ajouter une IA : un cas dans `AIProvider` et un type conforme à `AIProcess`.

Modèles, versions et niveaux d'effort sont demandés à l'outil installé, sans envoyer de message. Ils se règlent séparément pour les
questions et pour l'agent. Claude Code ne cite ses versions précédentes qu'en consultant Anthropic, avec sa
télémétrie permise : Lucarne ne le fait que sur demande (Réglages > IA > Chercher), et la coupe partout ailleurs.
La consigne personnelle est jointe à chaque conversation et apparaît dans le journal (⌘I).

## Apparence

Réglages > Apparence : cinq thèmes, six couleurs, tailles de texte et de fenêtre, transparence. Tout passe par `Theme.swift`.

## Code

- `core/` : moteur de recherche en Rust (parcours du disque, index, correspondance floue).
- `Sources/LucarneCore` : façade du moteur, calculs, protocole et règles d'accès de Claude.
- `Sources/Lucarne` : interface.
- `icon/make-icon.swift` : dessine l'icône (`swift icon/make-icon.swift`, puis `./build.sh`).

`./test.sh` lance tous les tests ; `LUCARNE_LIVE=1 ./test.sh` ajoute de vrais appels à Claude.
