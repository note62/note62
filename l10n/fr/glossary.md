# French glossary

Rules for every French text of the apps. The same address and the same names as the French pages of the website; standard actions as Apple writes them in macOS and iOS in French.

## Address and tone

- Formal address: **vous**, never *tu*. Requests to a person use the imperative of *vous*: "Choisissez un dossier."
- Buttons, menu items and titles of actions use the infinitive: "Enregistrer", "Créer une note".
- What an action does is described in the third person: "Ouvre la note quotidienne."
- Short, plain sentences in the present tense. No exclamation marks unless the English has one, no "veuillez" where an imperative is enough, no apologies that the English does not make.
- Do not add or soften facts. "Cannot" is "ne peut pas" or "impossible de", "may" is "peut", "is kept" is "est conservé".
- Failures: "Impossible de + infinitive", as in macOS ("Impossible d'enregistrer la note." with the typographic apostrophe).
- Gender: avoid participles that agree with the reader.

## Typography

- Sentence case everywhere: "Nouvelle note", not "Nouvelle Note", even where the English has title case.
- Accents on capitals: "État", "À faire".
- Narrow no-break space (U+202F) before `;`, `!` and `?`.
- No-break space (U+00A0) before `:`, inside guillemets (`« texte »`), before `%` and between a number and its unit.
- No space before `…`, `.`, `,` or a closing parenthesis.
- Quotation marks « », apostrophe ’ (U+2019), dash –.
- These rules do not apply inside code, addresses, keys of properties and examples to type (`due:`, `https://`, `every day`).

## Names of features

| English | French | Do not use |
| --- | --- | --- |
| vault | coffre | voûte, trousseau, dépôt |
| note | note | |
| folder | dossier | répertoire |
| subfolder | sous-dossier | |
| file | fichier | |
| attachment | pièce jointe | attachement |
| tag | tag | étiquette, balise |
| badge (colored label in the text) | badge | |
| badge (number on an icon) | pastille | |
| property, properties | propriété, propriétés | attribut |
| frontmatter | frontmatter (masculine) | en-tête |
| task | tâche | |
| due date | échéance | date due, deadline |
| overdue | en retard | |
| reminder | rappel | |
| repeat (of a task) | répéter, répétition | |
| daily, weekly, monthly, yearly | tous les jours, toutes les semaines, tous les mois, tous les ans | chaque jour, chaque semaine |
| state of a task or a habit: open, done | à faire, terminée | |
| priority | priorité | |
| view | vue | affichage (only for the act of displaying) |
| board (kind of a view) | kanban | tableau (that is a table) |
| table | tableau | |
| habit | habitude | |
| check off, tick (a habit, a task) | cocher | |
| streak | série | |
| goal (of a habit) | objectif | |
| journal | journal, journaux | |
| journal entry | entrée | |
| template | modèle | template |
| daily note | note quotidienne | note journalière |
| today's note | note du jour | |
| scratchpad | bloc-notes | |
| quick note, quick capture | note rapide, capture rapide | |
| Inbox (role of a folder, destination of a capture) | Boîte de réception | |
| Projects, Areas, Resources, Archive (folders) | Projets, Domaines, Ressources, Archives | |
| role (of a folder) | rôle | |
| favorites | favoris | |
| recents, recent notes | récents, notes récentes | |
| link | lien | |
| backlinks | rétroliens | liens entrants |
| outline (of a note) | structure | contour |
| heading | titre | en-tête |
| callout | encadré | |
| code block | bloc de code | |
| preview | aperçu | prévisualisation |
| editor | éditeur | |
| sidebar | barre latérale | |
| panel | panneau | |
| menu bar | barre des menus | barre de menus |
| tab | onglet | |
| theme | thème | |
| search, find | rechercher, recherche | chercher |
| search by meaning | recherche par sens | sémantique |
| index | index, indexer | |
| version history, version | historique des versions, version | |
| trash | corbeille | poubelle |
| archive (action) | archiver | |
| agent | agent | |
| external agent | agent externe | |
| wizard, setup assistant | assistant de configuration | assistant alone (reads as the agent) |
| conversation | conversation | chat |
| provider | fournisseur | |
| model (of AI) | modèle | |
| token (access) | jeton | |
| token (counted text of a model) | token | |
| Shortcuts | Raccourcis | |
| keyboard shortcut | raccourci clavier | |
| widget | widget | |
| scan | numériser, numérisation | |
| voice note | note vocale | |
| app | app (feminine) | application |

## Protection and encryption

| English | French | Do not use |
| --- | --- | --- |
| lock, unlock | verrouiller, déverrouiller | bloquer, fermer |
| locked note | note verrouillée | note bloquée |
| protect, protection | protéger, protection | |
| protected note | note protégée | |
| remove the protection | retirer la protection | désactiver |
| password | mot de passe | |
| passphrase | phrase secrète | mot de passe |
| recovery key | clé de secours (as in macOS) | clé de récupération |
| the 24 words | les 24 mots | |
| encrypt, encryption | chiffrer, chiffrement | crypter, cryptage |
| decrypt | déchiffrer | décrypter |
| encrypted | chiffré | crypté |
| readable (not encrypted) | lisible | en clair |
| key | clé | clef |
| Keychain | trousseau | |
| encrypted synchronization | synchronisation chiffrée | |
| encrypted transport | transport chiffré | |

`lock` is temporary (the content waits for the password), `protect` is permanent (the content is encrypted with the password). They are never exchanged. Some English texts say `lock` where the content is being encrypted for good; the French says `protéger` there.

The person keeps the recovery key, not the app: "I saved the key" is "J’ai mis la clé en lieu sûr", never "enregistré". In the texts of the conversion "readable" is "lisible (non chiffré)".

## Synchronization

| English | French | Do not use |
| --- | --- | --- |
| sync, synchronize | synchroniser | |
| synchronization | synchronisation (label of a narrow bar: Synchro) | sync |
| letter case (of names) | majuscules et minuscules | casse (only in the find bar: Respecter la casse) |
| server | serveur | |
| device | appareil | périphérique |
| conflict | conflit | |
| resolve a conflict | résoudre un conflit | |
| keep both | garder les deux | |
| the local version, the version on the server | la version locale, la version du serveur | |
| merge | fusionner, fusion | |
| upload | envoyer, envoi | téléverser, uploader |
| download | télécharger | |
| overwrite | remplacer | écraser |
| copy (noun) | copie | |
| backup | sauvegarde | |
| storage | stockage | |
| conversion (to a new place) | conversion | |

`save` is "enregistrer", except for the recovery key; "sauvegarde" is only a backup.

## Deletion

| English | French |
| --- | --- |
| delete | supprimer |
| delete permanently, for good | supprimer définitivement |
| remove (from a list, a setting) | retirer |
| move to the trash | placer dans la corbeille |
| empty the trash | vider la corbeille |
| restore | restaurer |
| discard (changes, text) | abandonner |
| cannot be undone | irréversible: "Cette action est irréversible." |

"Remove" is never "supprimer" when the files stay where they are, and "delete" is never "retirer".

## Standard actions

| English | French |
| --- | --- |
| Settings | Réglages |
| Cancel | Annuler |
| Undo, Redo | Annuler, Rétablir |
| Done (button) | Terminé |
| Save | Enregistrer |
| Close | Fermer |
| Continue | Continuer |
| Skip | Ignorer |
| Try Again | Réessayer |
| Not Now | Plus tard |
| Turn On, Turn Off | Activer, Désactiver |
| Open Recent | Ouvrir l’élément récent |
| Show in Finder | Afficher dans le Finder |
| Quick Look | Coup d’œil |
| Paste and Match Style | Coller et adapter le style |
| Rename, Duplicate, Move | Renommer, Dupliquer, Déplacer |
| Pin, Unpin | Épingler, Détacher |
| Share | Partager |
| Sort By, Group By | Trier par, Regrouper par |
| Replace | Remplacer |
| Find Next, Find Previous | Rechercher le suivant, Rechercher le précédent |
| Bulleted List, Numbered List | Liste à puces, Liste numérotée |
| Strikethrough, Highlight | Barré, Surligner |
| Zoom In, Zoom Out, Actual Size | Zoom avant, Zoom arrière, Taille réelle |
| Every day | Tous les jours |
| Never | Jamais |

## Not translated

Names of files and folders that the app writes into a vault stay English: `Scratchpad.md`, the folders `Inbox`, `Projects`, `Areas`, `Resources`, `Archive`, `Daily Notes`. A text about the folder says "le dossier Inbox"; the role of the folder is translated.

Note62, note62d, n62, Markdown, Mermaid, PlantUML, Graphviz, Markmap, LaTeX, WebDAV, S3, MCP, ACP, API, Git, YAML, JSON, Raycast, Finder, Touch ID, Face ID, iCloud Drive, names of providers and models, names of files (`AGENTS.md`), keys of properties (`habit`, `id`, `due`) and texts that a person types in English for Note62 to read (`every day`, `3x week`).

## Plural forms

French has `one` (0 and 1), `many` (whole millions) and `other`. `many` has the text of `other`: the apps show digits, and "de" stands only after the word "million" ("1 000 000 notes").
