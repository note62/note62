# 24 – Translations

English is the source language of the apps. A new language is translated outside the catalogs, in `l10n/<code>/`, and `scripts/l10n.py` writes it into all of them at once when it is complete. Half a language must never be in a catalog, a string table or in `TextLanguage.allCases`: a system set to that language would choose it and show a mix with English.

The apps for the Mac, iPhone and iPad, their widgets, extensions and Shortcuts are translated. `note62d`, `n62`, the MCP tools and the texts for models stay in English. Czech is written into the catalogs directly, it has no folder in `l10n`.

## Files of a language

| File | Content |
| --- | --- |
| `glossary.md` | words, names of features and the tone; read it before translating |
| `notes.json` | notes, editor, preview, files, templates, search |
| `tasks.json` | tasks, views, habits, journals, widgets, Shortcuts |
| `sync.json` | synchronization, encryption, locks, passwords, vaults, conflicts, versions, trash |
| `app.json` | settings, agent, themes, menus, sharing, everything else |
| `source/<area>.json` | written by the tool: the English texts the translations of an area (`notes`, `tasks`, `sync`, `app`) were made from |

A file is one object sorted by key, with one text per line. The key is the key of the catalog, the value is:

- the translated text: `"Open": "Öffnen"`,
- the plural forms of the language, where the English text has them: `{"one": "%lld Notiz", "other": "%lld Notizen"}`; Spanish and French also have `many`,
- for a text with a counted part inside a sentence, the sentence and its parts: `{"text": "%#@notes@ und %#@files@", "notes": {"one": …}, "files": {"one": …}}`.

The placeholders are the same as in English. Their order may change only when they are numbered: `%2$@ … %1$@`. A percent sign in a text with placeholders is `%%`.

A key has one translation in all catalogs. When a word needs another one somewhere, an exception stands next to it, with the name of the catalog from the work list: `"Open@@iOS widgets": "Offen"` (a task that is not done, not the command).

## Commands

```sh
scripts/l10n.py export <folder> [--language de]   # work lists: English, Czech, catalogs, places in the code
scripts/l10n.py format de                         # sorts the files, one text per line
scripts/l10n.py accept de ["key" …]               # records the English texts in source/
scripts/l10n.py check [--strict] [de …]           # keys, placeholders, plural forms, order, changed English texts
scripts/l10n.py write de es fr                    # writes complete languages into all catalogs and string tables
```

`check` runs in CI and in `make test-scripts`. While a language is not switched on, it only counts the missing texts; with `--strict`, or once the language is in `TextLanguage.allCases`, a missing text is an error. For a language that is switched on it also compares the catalogs with `l10n`, so a translation is changed in `l10n` and written, never in the catalog.

`write` refuses a language that is not complete. It changes only the languages it is given and keeps the order and the style of the files; running it again changes nothing.

## Changed English texts

In the apps the English text is the key itself: a changed text is a new key, so the check reports the old translation as unknown and the new one as missing. The string tables of the packages, the usage texts of `Info.plist` and the plural texts have a key of another form. For them `source/<area>.json` holds the English text of the translation. Every area has its own file, so the areas of a language can be translated in separate PRs. When the two differ, the check fails until the text is translated again and accepted by its key: `scripts/l10n.py accept de "date.today"`. Without a key, `accept` records only new translations and never hides a changed text.

## Adding a language

1. Add its plural forms to `PLURAL_FORMS` in `scripts/l10n.py`.
2. Export the work lists, write `glossary.md` and then the four files. They can come in more PRs; nothing shows in the apps yet.
3. Add the case of `TextLanguage` with the texts the compiler asks for and the table of typed dates in `NaturalDue.prepared`. They do not show yet. A second reader checks the glossary and the texts about encryption, passwords, synchronization and deletion.
4. When `scripts/l10n.py check --strict <code>` passes, one PR switches the language on: `scripts/l10n.py write <code>`, the language in `TextLanguage.allCases` and its table in `NaturalDue.tables` (docs/09, "Adding a language"), and pictures of the main views in the language. The generated lines do not count into the size of the PR.

## New texts

A PR with a new text adds English and Czech to the catalog as before. For every language that is switched on it adds the translation to `l10n/<code>/` in the words of the glossary and runs `write`; `scripts/l10n.py export <folder> --language <code>` lists what is missing. A language that is not switched on yet waits for its translator.

This is strict: once a language is switched on, a missing translation is an error in the CI of every PR, not a warning that waits for a release. So a mix with English never gets into `main`.

Before a release `scripts/l10n.py check --strict` has to pass for every language of the release.

`export` also names the texts of the apps that no code uses. They are not worth translating; before deleting one from the catalogs, make sure that its key is not put together at run time.
