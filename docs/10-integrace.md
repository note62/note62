# 10 – Systémové integrace

## Sdílení a web clipper (Share extension, iOS i macOS)

Z libovolné aplikace přes Sdílet → Note62.

| Vstup | Výsledek |
| --- | --- |
| URL ze Safari | nová poznámka s titulkem, URL, výběrem textu jako citací; volitelně celý článek převedený na Markdown |
| Text | nová poznámka nebo připojení na konec vybrané poznámky |
| Obrázek / PDF / soubor | příloha + poznámka s embedem |

- Okno rozšíření: cíl (**Inbox** výchozí, denní poznámka, vybraná poznámka – připojit na konec), název, tagy, volba „Celý článek“.
- **Celý článek:** extrakce hlavního obsahu stránky. Na iOS přes JavaScript preprocessing v Safari (`NSExtensionJavaScriptPreprocessingFile`) – dostaneme DOM stránky tak, jak ji uživatel vidí, včetně stránek za přihlášením. Extrakce Readability.js + převod Turndown na Markdown. Obrázky z článku stáhne aplikace jako přílohy. Hotovo v #1560, viz [níže](#the-article-of-a-page-from-safari-1560).
- Nová poznámka ze sdílení má frontmatter `source_url`, `captured`, `type: source` (návrh, nastavitelné šablonou „Clip“).
- Extension zapisuje rovnou do vaultu přes App Group kontejner nebo bookmark sdílený s aplikací a `NSFileCoordinator`. Synchronizace proběhne po otevření aplikace nebo na pozadí.
- Limit paměti rozšíření (~120 MB na iOS, neověřeno pro aktuální verzi) – žádný index ani náhled v rozšíření, jen zápis souboru.

### Mac: „Přidat do WebClips“ (#803)

Na Macu (přímá distribuce) jde sdílet stránku nebo cokoli s odkazem položkou **Note62** v systémovém menu Sdílet (okno po jejím výběru se jmenuje „Přidat do WebClips“). Pravidla cíle, názvu souboru a obsahu platí i pro rozšíření Safari (#722). Ze Safari se ukládá celý článek jako na iPhonu, viz [The article of a page from Safari](#the-article-of-a-page-from-safari-1560).

- **Rozšíření** (`Apps/Note62-ShareExtension`, target `Note62-ShareExtension`, bundle ID `com.note62.app.direct.share`): Share extension `com.apple.share-services`, nabízí se jen pro sdílenou webovou adresu (`NSExtensionActivationSupportsWebURLWithMaxCount`). Položka v menu se jmenuje jen **Note62** (všechny jazyky, `CFBundleDisplayName` v `Info.plist` a `InfoPlist.xcstrings`, #836); nadpis okna rozšíření zůstává „Přidat do WebClips“. Okno sdílení má **Název** (předvyplněný titulkem stránky, jinak doménou; jde upravit), **Tagy** (volitelné, oddělené mezerou nebo čárkou, `#` smí být), náhled adresy a označený text, pokud ho sdílející aplikace poslala (jako text, který se nerovná adrese ani titulku), a tlačítka Zrušit / Uložit (Return uloží, Esc zruší). Ikony jsou jen z Lucide přes `AppIcon`, barvy z palety tématu (`ThemePalette`) podle systémového vzhledu, texty v `Localizable.xcstrings` (cs, en). Uložení složí `ShareClipDraft` (`VaultKit`, testovaný bez oken) do záznamu `ShareClip` a zapíše ho do schránky (`ShareClipMailbox.submit`); okno se zavře. Selže-li zápis, okno zůstane otevřené s chybou. Bez App Group (nepodepsaný build) okno řekne, že sdílení není nastavené, a Uložit je neaktivní. Cíl ani poznámku okno nenabízí: cíl je dán pravidly níže, formát záznamu se nemění.
- **Předání:** rozšíření (sandbox) vidí vault jen přes aplikaci, proto zapíše záznam do **schránky ve sdíleném kontejneru** (App Group) a skončí. Schránka je složka `ShareClips` v kontejneru, záznam je jeden soubor JSON (`ShareClip` v `VaultKit`: `url`, `title`, `tags`, `selection`, `captured`), publikovaný atomicky (skrytý dočasný soubor, pak přejmenování), takže aplikace nikdy nečte půlku.
- **Identifikátor App Group** je build nastavení `NOTE62_APP_GROUP` (`Config/Local.xcconfig`, vzor v `Local.xcconfig.example`), aplikace ho čte z klíče `Note62AppGroup` v `Info.plist`. Prefix týmu doplní podpis, v repu není. Bez App Group (prázdné nastavení, nepodepsaný build, testy) schránka není a nic se neděje.
- **Převzetí:** `ShareClipIntake` projde schránku při startu aplikace a pak při každé změně složky (sledování složky). Aplikace běží i jen v menubaru, takže poznámka vznikne hned; jinak při příštím spuštění. Vault je ten, který má rychlá poznámka v menubaru, jinak poslední aktivní.
- **Nic se neztratí:** záznam se smaže až po zapsané poznámce. Nečitelný záznam nebo adresa, která není `http(s)`, se odloží do `ShareClips/rejected/` s důvodem v souboru `.error.txt` a zapíše do logu (`app.note62`, `share-clips`). Poznámka nese ve frontmatteru `share_id` (identita záznamu), takže přerušený import (pád po zápisu poznámky, selhání značky nebo mazání) při dalším průchodu poznámku najde (čtou se jen soubory změněné od sdílení) a nezaloží podruhé; zamčenou poznámku nejde přečíst, tam by duplicita mohla vzniknout. Záznam, jehož poznámku se nepodařilo zapsat (zamčený vault, chyba disku), zůstane a zkusí se znovu při dalším běhu.
- **Cíl:** složka `WebClips` ve složce s rolí Zdroje (bez role `Resources/WebClips`), chybějící se založí. Zápis jde vlastní zápisovou cestou aplikace (`captureWebClip`): vytvoření výlučně, kolize dá pořadové číslo (`Název 2.md`), zamčená nebo chráněná složka dostane jen šifrovanou poznámku, nikdy prostý text.
- **Název souboru** (`WebClipNote`): titulek, znaky `/ : \ [ ] # ^ | * ? " < >` a řídicí znaky se nahradí mezerou, mezery se sloučí, úvodní tečky se vynechají, název se zkrátí na 80 znaků na hranici slova (bez koncových mezer a teček), prázdný titulek dá doménu (bez `www.`).
- **Obsah:** frontmatter `source_url`, `captured` (UTC), `type: source`, případně `tags`; pod ním odkaz `[titulek](url)` a označený text jako citace (`> `).

### Shared record and takeover (#1353)

The record of the mailbox (`ShareClip`) also carries what the iPhone and the iPad share; the records of the Mac stay readable, every added field is optional.

- **Fields:** `url` (empty for a text), `title`, `tags`, `selection`, `text`, `comment`, `place` (`inbox`, `webclips` or `folder:<path>`), `vault` (of a chosen folder), `files` (path and whether it is a photo), `captured`.
- **Note:** an `http(s)` address makes a web clip as below, with the comment as a paragraph after the link. Contact cards that came with an address are attached to its web clip, with links at the end. A text makes a note with `share_id`, `captured` and `tags`, the comment and the text; its name is the title, else the first line.
- **Place:** without a choice a web clip goes to WebClips and a text or files to the Inbox. A chosen folder is used only in the vault it was chosen from and while it exists, otherwise the default applies. A locked folder gets an encrypted note or nothing. A file for a locked folder waits, and the app says once which file and which folder it is and what to do: remove the protection, or share the file again to another folder.
- **Places of the window:** the app leaves `SharePlaces.json` (the vault and its folders) in the shared container. A locked folder and everything in it is never listed, and no folder is while the marks of the protected folders cannot be read ([docs/16](16-zamcene-poznamky.md)). The list goes when its vault is removed from the app or its folder cannot be reached; the taps in the widgets of a removed vault that were not written yet go with it.
- **Container:** `SharedContainer` (`VaultKit`) reads the identifier (`Note62AppGroup` in `Info.plist`), gives the folder, says what is missing and writes files that cannot be read while an iPhone or iPad is locked. A record that cannot be read for that reason waits; only a record that does not decode is put aside.

### iPhone and iPad: share to Note62 (#1353)

**Note62** is in the share sheet for one web address, a text, and pictures, videos, PDFs and other files.

- **Extension** (`Apps/Note62-iOS-ShareExtension`, `com.note62.app.share`). The model and the reading of the shared items are those of the Mac extension (`Apps/Note62-ShareExtension`), the window is its own: title, place (Inbox, WebClips and the folders of the app; WebClips for an address, the Inbox for a text), tags, comment, a preview, Cancel and Save. The window has no navigation bar: its buttons are the flat ones of the app (docs/09). After Save one is back in the app one shared from; Save and Cancel do nothing more while the window closes, so one share makes one record.
- **Files:** the extension copies them into the mailbox while the window is open, without loading or decoding them (an extension has about 120 MB of memory). At most 20 files, 256 MiB each and 512 MiB together; the window says what it leaves out, and also a folder, a file that cannot be read or a failed copy (a full disk).
- **Title of a page (#1558):** the title of the shared item, else, next to a web address, its content text when that is one line of at most 300 characters that is no address (Safari and the standard share sheet send the page title there), else the host. The same on the Mac. The rules are `SharedReading` (`VaultKit`).
- **Address with a contact card** (a map shares a place like this): the address wins, so it is a web clip in WebClips. A card that holds nothing besides the address and the title or the selected text is dropped; any other card, also one that cannot be read or is bigger than 64 KiB, stays as an attachment of the web clip. With another file in the same share it is a note of files.
- **Note of files:** one note for all files of one share, with a link to each, then the address and the text that came with them. The files become attachments by the rules of inserted ones ([docs/05](05-prilohy.md)): the folder `attachments/` next to the note, the name of the file with date and time, a photo of the library named after the note and HEIC converted to JPEG, a photo without its location. The note is named by the title, else the file (a photo: `Shared photo`). The place is the Inbox unless another is chosen. A locked folder takes no files: the window says so and Save is off; a record for a folder locked afterwards waits in the mailbox.
- **Interrupted:** the files are in place before the record that names them appears. The app removes the record only after the note is written; a run after an interrupted one takes an attachment that is already stored (same name and bytes, or the same picture without its location) instead of a second copy. Files of a window closed without Save are removed after a day.
- **Vault:** the window offers no choice of vaults; the note goes into the vault used last. A chosen folder counts only in the vault it was listed from.
- **Takeover** (`ShareTakeover` in the app): when a vault is opened and scanned (before that nothing is taken or listed), when a window becomes active, when the mailbox changes while the app runs, and at the start of the background refresh, before the synchronization. One intake serves all windows; with windows of different vaults on the iPad the vault of the window that was active last takes the records, and a window in the background does not replace it (`ShareDestination`). The background refresh is asked for only for the synchronization and the notifications, so a record can wait until the app is opened.
- **Folders for the window:** written when the app takes over, when it is left and when the locked folders change.
- **Without the App Group** (unsigned builds, `NOTE62_IOS_SHARING` not set, see [docs/11](11-distribuce.md#sharing-to-note62-owner-once)) the window says that sharing is not set up and Save is off.

### The article of a page from Safari (#1560)

`ArticlePreprocessing.js` (source `Web/clipper`) runs in the page before the share window opens and hands over the address, the title, the selected text and, for a page with an article, its Markdown and a plain preview. The page is hostile input, so only that leaves it:

- links and pictures only with `http`/`https`; everything else keeps its text or is left out, as are forms, frames, scripts and tracking pixels,
- page text makes no HTML, link, embed, tag, task, math or comment in the note; a code block keeps only the name of a language of plain code (never a view or a diagram); tables are written by our own rule, never as HTML,
- **the main picture** (#1586) is often outside the element with the text, where the reader does not look. It is the first picture between the headline and the text, else the one the page names as its own (`og:image`), and comes before the text with its caption, once, also when the text has it in another size (one named by the page and already in the text stays there). It has to be in a `figure` or `picture`, or at least 300 points wide; logos, drawings, faces of authors, advertisements, hidden pictures, pictures narrower than 200 points or lower than 100 and those of side columns or linking to another page are not it,
- the address of a picture comes from `srcset`, a lazy-loading attribute, `src` or the sources of its `picture` for the screen, whichever is not only a placeholder (a `data:` address, a name like `blank` or `blur`, a width up to 64 pixels); of a set the biggest one up to 2000 pixels wide,
- **advertising** is left out: a box with no more than a label (at most 100 characters, no heading, list, table, quote, code or caption) whose class or `id` has a word for advertising, and an icon (up to 64 points wide, or a drawing of unknown size) without a text that links to an address with such a word. There is no list of sites, so a block that looks like the article stays,
- a page of more than 50 000 elements or an article over 1 MiB of Markdown gives only the link (the memory of an extension).

**Window:** with an article the window has, under the title, the choice **Whole Article** / **Link Only** (two flat buttons, the whole article first at every share) and shows the beginning of the article as plain text. Without an article, and from other apps, there is only the link as before. `SharedPage` (`VaultKit`) checks once more what the script handed over.

**Mac:** the same script, choice and pictures in the window "Add to WebClips". Apple documents the script for Share extensions of macOS too ([App Extension Keys](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/AppExtensionKeys.html)); when Safari does not run it, the window offers the link as before.

**Record and note:** `ShareClip.article` holds the Markdown with the web addresses of the pictures. The note has the title of the article as a heading of level 1, under it the link with the name of the site as its text (`[example.com](https://example.com/article)`), the comment, the selected text as a quote and the article, whose headings start at level 2. In the heading the title is only text: nothing in it makes a link, a tag, an embed or formatting, and it stays on one line. With **Link Only** the text of the link is the title and there is no heading.

**Pictures:** the app downloads them when it takes the record (`ArticlePictures`), not the extension, which has little memory and closes on Save.

- Limits: `https` only, 40 pictures, 15 MiB each, 40 MiB together, 10 s without an answer, 30 s for an article (8 s in the background refresh). No cookies, no cache, in memory only.
- They are stored like the pictures of Download to Vault ([05](05-prilohy.md)), so the setting that removes the location of photos applies. One that is missing (offline, an error, a sign-in, over a limit, no picture, a location that cannot be removed) keeps its web address; the note is written without waiting, and Download to Vault can fetch it later.
- **Public hosts only** (`PublicHost`): a name of the local network, or one whose addresses are not all public (loopback, private, link-local, reserved, also inside IPv6), is not asked, nor is a redirect to one. `URLSession` resolves the name once more, so a server that changes its answer in between gets one request through.
- **Protected folder:** nothing is downloaded and the pictures stay links; the note is encrypted or not written. The folder is checked again after the download.
- **Interrupted:** a cancelled run writes nothing and the record waits; the next one takes a picture that is stored already (same name and bytes) and finds a written note by its `share_id`.

## Rozšíření Safari (iOS a Mac)

Rozšíření Safari (Safari Web Extension) uloží stránku, na kterou se uživatel dívá, jako poznámku (#722, zatím odloženo). Doplňuje sdílení výše: na Macu tlačítko v liště Safari, na iPhonu a iPadu položka v nabídce stránky (ikona „aA“ nebo dílek skládačky). Jedno rozšíření pro obě platformy, hlavní je iOS. Na Macu už jde stránku do WebClips poslat i z menu Sdílet, bez rozšíření Safari, viz [Mac: „Přidat do WebClips“](#mac-přidat-do-webclips-803) (#803).

- **Cíl:** `WebClips` ve složce s rolí Zdroje (bez role `Resources/WebClips`), chybějící složka se založí. Chráněná složka viz Zápis níže.
- **Název souboru je titulek stránky** (v okně jde upravit), zkrácený nejvýš na 80 znaků na hranici slova, bez znaků, které název souboru nesnese; prázdný titulek dá název podle domény. Existující soubor se nepřepíše, nový dostane pořadové číslo (`Fancy stránka 2.md`).
- **Okno:** název, tagy, volba Celý článek (výchozí), Jen výběr, Jen odkaz; po uložení potvrzení s odkazem do Note62 (`note62://open?vault=<vaultID>&note=<ID poznámky>`, tvar z #1030; zápisu odkazu se to týká, až potvrzení vznikne).
- **Obsah:** frontmatter `source_url`, `captured`, `type: source` (a `tags`), pod ním článek jako Markdown. Hlavní obsah stránky vytáhne Readability a na Markdown ho převede Turndown, obojí v rozšíření nad DOM stránky v Safari (funguje i za přihlášením). Obrázky zůstávají odkazy. Nové závislosti se zapíšou do [11](11-distribuce.md).
- **Zápis: otevřená otázka, rozhodne se před vývojem, pro iOS a Mac zvlášť.** Rozšíření běží v sandboxu jako samostatný proces a do kontejneru aplikace (výchozí vault na iOS „Na mém iPhonu / Note62“) nevidí. Možnosti:
  - **A – sdílená schránka:** rozšíření uloží hotový Markdown do schránky ve sdíleném kontejneru (App Group) a zůstane se v Safari bez dotazů a přepínání. Aplikace schránku převezme při příštím otevření nebo na pozadí a poznámku založí vlastní zápisovou cestou (název, žádné přepsání, synchronizace; do chráněné složky ji zašifruje, klíč má aplikace). Funguje s vaultem kdekoli. Nevýhoda: poznámka je ve vaultu až po otevření Note62 nebo po běhu na pozadí (iOS ho pouští, kdy uzná za vhodné); potvrzení nabídne „Otevřít v Note62“ pro okamžité převzetí. Při více vaultech dá okno výběr ze seznamu, který aplikace do schránky zapisuje.
  - **B – předání odkazem (jako jiné aplikace):** rozšíření otevře `note62://clip?…` s obsahem, systém se zeptá na otevření, přepne do Note62 a ta poznámku hned uloží. Poznámka je ve vaultu okamžitě, ale za cenu dotazu a přepnutí aplikace; dlouhý článek se do odkazu nemusí vejít (pak přes schránku z A).
  - **C – jen Mac, přes běžící aplikaci:** zápis přes místní MCP server s vlastním tokenem klienta (#719). Okamžité a bez přepínání, ale jen když Note62 běží (s ikonou v horní liště běží pořád, #718).
- **Rozdělení:** část A společný základ a iOS (okno, Jen odkaz a Jen výběr, název souboru, zápis), část B Celý článek, část C totéž rozšíření na Macu.

## Widgety (WidgetKit)

| Widget | Velikosti | Obsah |
| --- | --- | --- |
| **Dnes** | S, M, L, zamykací obrazovka | úkoly na dnes a po termínu, odškrtnutí přímo ve widgetu (interaktivní widget přes App Intent) |
| **Rychlé zachycení** | S, zamykací obrazovka, Control Center | otevře aplikaci rovnou v nové poznámce v Inboxu / nový úkol |
| **Poznámka** | M, L | vybraná připnutá poznámka (prvních pár řádků) |

When two windows of the iPad show different vaults, the widgets show the vault of the window that reported last, the one last brought to the front or last changed; a change in the other vault does not replace it.

- Data pro widget: aplikace zapisuje malý JSON snapshot (úkoly na dnes) do App Group při každé změně indexu a volá `WidgetCenter.reloadTimelines`. Widget nečte vault ani index přímo.
- Odškrtnutí ve widgetu spustí App Intent, který upraví řádek v souboru (`TasksKit`) a aktualizuje snapshot.

### Widget Today on the iPhone and the iPad (#1354, part 1)

The first of the widgets: **Today** in the sizes small, medium and large. The widget Habits and the widgets of the lock screen are described below.

- **Content:** the number of overdue tasks and tasks of today, and as many of them as fit, overdue first: a small box with the state, the priority, the text and the due time. The colors are those of the theme of the app, light and dark.
- **Checking:** a tap on the box checks the task in every size. The box is checked at once and the row is marked as not yet written (struck through, a clock, VoiceOver "Done, not yet saved"). The intent always leaves a record first (below). From iOS 27 it runs in the app in the background (`allowedExecutionTargets` `.main`; only in a build made with the SDK of iOS 27, Xcode 27 or newer, which the CI of Xcode 26 does not have, so its builds behave as on iOS 26, also for habits): the app writes the note at once, opening the vault without a window when none shows it, and sends the change. On iOS 26 it runs in the widget extension and the note is written when Note62 is opened next, or in its background refresh; so it is on iOS 27 when the vault cannot be opened. A checked box cannot be unchecked in the widget.
- **Tap:** in the medium and large size a task opens its note (`note62://open`); a note without a stable ID and the small widget open the app. The quick buttons at the top have their own actions (below).
- **Snapshot:** `widget-today.json` in the App Group. The app writes it for the vault on the screen whenever the index, the day or the theme changes, and in the background after a notification button or a synchronization with changes, for the vault it already shows. It holds at most 50 tasks of today, earlier and the next 7 days, and the counts of all of them. The widget reads only this file, never the vault or the index.
- **Colors:** the snapshot has the colors of the theme for the light and the dark appearance, worked out by the app so that they read on the background of the widget: background, text, accent, the states (`state.*`) and the pair of an overdue date (`overdue.*`). With the pair the time of an overdue task lies on it; without it, and in a tinted widget, the time is only written in the danger color.
- **Midnight:** the widget has a timeline entry for every following midnight and due time, so "today" and "overdue" change without the app. After the seventh day it asks to open Note62.
- **Locked notes:** their tasks are never in the snapshot, also while the vault is unlocked. Locking a note takes its tasks out before the file is encrypted. The tasks of a note that is not downloaded are only counted, with the number known last: nobody can tell whether it was locked meanwhile. Another vault on the screen, no vault or a removed vault delete the snapshot.
- **File protection:** readable after the first unlock of the device (widgets are drawn while it is locked); task texts are privacy sensitive.
- **Without the App Group** (unsigned builds, `NOTE62_IOS_SHARING` not set, [docs/11](11-distribuce.md#sharing-to-note62-owner-once)) nothing is written and the widget says to open Note62.
- macOS: stejné widgety na ploše a v Centru oznámení.

### Widget Habits on the iPhone and the iPad (#1354, part 2)

Sizes small, medium and large. It lists **every habit planned today**, also the checked ones and those whose goal is met, by name; a habit of days that are not today is not listed. A row has the square box with the mark of the app (color and sign: `check`, `!`, `×`), the name and, in the medium and large size, the goal with the progress as below Today in the app. Three habits fit, nine in the large size; the rest is counted.

- **Checking:** a tap on the box checks today, never unchecks. It leaves the same record as a task, with the day of the tap instead of a line, so a tap before midnight that is written after it keeps its day. Until then the box is checked, the row shows a clock instead of the progress. Writing, the intent on iOS 27 and the refusals are those of the tasks (below): a locked note and a note that is no habit any more are not written and the app says so; a day that is checked already needs nothing.
- **Snapshot:** the habits are in `widget-today.json` with the tasks, at most 20, those planned on the day of writing first. The app judges each of the days the snapshot knows, with the words in its language, so the widget has no rules of goals and the states change at midnight without the app. Habits of locked notes are never in it.
- **Tap:** in the medium and large size a habit opens its note; a note without a stable ID and the small widget open the app.

### Widgets of the lock screen on the iPhone and the iPad (#1354, part 4)

One widget, **Tasks Today**, in three forms: a circle with the number of tasks for today, a line with the same number, and a rectangle with the number, the next task and its time. The number is that of the widget Today: overdue tasks and tasks of today, without those checked in a widget. The next task goes by time among those not checked: the first task of today whose time is still ahead, else a task of today without a time, else an overdue one of an earlier day; a task of today whose time has passed comes only when nothing else is left. The widget changes by itself when a time passes and at midnight. A check in Today reloads it at once, also while the app is not running.

- It reads the snapshot of Today, whose format it does not change. The system draws it in one color, so it takes no colors of the theme. It checks nothing; a tap on the rectangle opens the note of the next task, else the app.
- The text of a task and its time are privacy sensitive: they are redacted when the person does not allow such content on the locked device. The circle and the line have only the number. Tasks of locked notes are never in the snapshot.
- When the snapshot does not reach the day or the app has written none, it asks to open Note62.

### Checks made in a widget: records and takeover (#1354, part 2)

A check is a record that the app writes into the note later (ADR 0013).

- **Record:** one JSON file per tap in `TaskChecks/` of the App Group, published and put aside by the same code as the records of the Share extension. It names the vault, the path and stable ID of the note, the line the widget saw and its number, and the time of the tap. It is readable after the first unlock of the device.
- **Takeover:** the iOS app writes the records of the vault of the window at the start, when a window becomes active, when the folder changes and in the background refresh, with the code of the views. A record is deleted only after the note was saved or the check was refused; records of another vault wait, and so does the check of a note that is not downloaded: iCloud is asked for it and the app tries again after 20 seconds and at the next opening. The record of a habit has the day instead of the line.
- **Never written:** a locked note, a cancelled or postponed task, a line that is gone or there more than once. Where the line of the record reads otherwise and a done task reads like it, no other line with the same text is completed: a check made twice, or a record that could not be deleted, never completes a second task (for a repeating task, whose completion adds a line, the app then says that it was not written). A task that is done already stays as it is. The app says why a check was not written.

### Quick buttons on the iPhone and the iPad (#1354, part 4)

Four buttons: **New Note**, **New Task**, **New Scan** and **Open Note62**. They are in two places.

- **In the widget Today:** a row of icons above the tasks, on by default. The setting **Quick Buttons** of the widget turns it off. With the row the widget shows one task fewer, the large size two fewer.
- **The widget Quick Buttons:** small (2 × 2), the four buttons with their names. It shows no content of the vault; from the snapshot it takes only the colors of the theme.
- **New Task** and **New Scan** open the links `note62://new-task` and `note62://scan` (above).
- **New Note** is a button with an App Intent (`WidgetNewNoteIntent`, `supportedModes` `.foreground(.immediate)`): it opens the app and does what New Note of the app icon menu does, after the vault is open. The intent is not shown in Shortcuts or Spotlight and no link leads to it.
- **Open Note62** has no action of its own: a tap on a widget opens the app.

## App Intents (Zkratky, Siri, Spotlight akce)

| Intent | Parametry |
| --- | --- |
| Vytvořit poznámku | název, text, složka, šablona |
| Přidat do Inboxu / připojit k poznámce | text, poznámka |
| Přidat úkol | text, termín, priorita, tag, poznámka (výchozí Inbox) |
| Otevřít poznámku | poznámka (entity s vyhledáváním) |
| Otevřít denní poznámku | datum |
| Najít poznámky | dotaz → seznam poznámek (pro další kroky ve Zkratkách) |
| Úkoly na dnes | → seznam úkolů jako text |
| New Journal Entry | text, journal |

- `AppEntity` pro poznámky a úkoly, takže je Zkratky a Siri znají jménem (poznámky hotové; úkol jen jako výsledek Dnešních úkolů).
- App Shortcuts s frázemi („Přidej úkol do Note62“) anglicky i česky. Siri česky neumí ([seznam jazyků](https://www.apple.com/ios/feature-availability/), ověřeno 29. 12. 2026), české názvy a fráze proto platí v aplikaci Zkratky a ve Spotlightu, hlasem jen v jazyce, který Siri podporuje. Fráze neobsahují názvy poznámek.
- Akční tlačítko na iPhonu a ovládací prvky v Control Center: Rychlé zachycení. Hotové: ovládací prvky Nová poznámka a Nový úkol (`QuickCaptureControls`), které si uživatel sám přidá do Control Center, na zamykací obrazovku nebo na Akční tlačítko. Otevřou aplikaci stejnou cestou jako tlačítka widgetu a nabídka ikony; samy nic nezapisují.

### Stav

- **iPhone, iPad and Mac (#1508):** the same intents, in `Apps/Note62-Intents`, which the iOS app and both Mac apps compile. What differs is `IntentPlatform` of each app; for the Mac see the end of this section.
- Hotové záměry: Nová poznámka (název, text, složka, šablona), Přidat do Inboxu, Přidat úkol (text, termín, priorita, tag, poznámka), Otevřít denní poznámku (datum), Otevřít poznámku a Připsat do poznámky (poznámka ze seznamu nebo z hledání), Najít poznámky (text, počet), Dnešní úkoly, Odškrtnout návyk (den, hodnota) a Nový zápis do deníku (text, deník). `AppShortcutsProvider` je v `Apps/Note62-Intents/`, fráze jsou tamtéž v `AppShortcuts.xcstrings` (cs, en).
- Záměry běží v procesu aplikace a zapisují přes `VaultSession`, žádná druhá cesta zápisu. Nová poznámka a Inbox míří do složky s rolí Inbox (jinak `Inbox/`), úkol na konec `Tasks.md` v ní (jako agentní nástroj `add_task`). Vlastní rozšíření App Intents není: z rozšíření se dá dostat jen k App Group, ne k vaultu.
- **On screen or in the background (#1508):** an intent that shows a note opens the app; Add to Inbox, Add Task and Append to Note run in the background (`supportedModes` `.background`). They use the window that has the vault, else the vault used last is opened without a window, as for a button of a notification (`IntentVaults`); on the Mac the one in the background is used when it is that vault. A window that opens the same vault meanwhile has its own session and shares the one synchronization.
- **Lists:** Find Notes (full text, all the words, at most 50) and Tasks for Today (the open tasks of the view Today, with those from before) return notes and tasks for the next steps. They run in the background, ask for the unlocked device and leave out what the rules for notes below leave out. When it is not known which folders are protected they fail with a message: an empty list would say that there is nothing. A task carries its text, due date, priority, tags and note; no step takes a task as a parameter.
- **Check Habit:** checks a day of a habit (today, or a chosen day that is not to come). A value (minutes, a count) is written behind the date; the shortcut asks for it when the newest day of the record has one. A day that is checked already stays as it is, and a different value for it is an error, not a success. Habits are offered by the rules for notes.
- **New Journal Entry:** writes a new entry of today to a chosen journal, in the background and on the unlocked device. It only writes (`VaultSession+IntentJournals.swift`): in a protected journal the entry is encrypted with the public key and the journal stays locked; without the key nothing is written.
  - A journal without protection is offered like a folder. A **protected journal** is offered by name only when the person allows it for that journal, off by default: on the iPhone and iPad in Settings › Spotlight, section "Shortcuts and Siri", on the Mac in the settings of the journal. An excluded folder wins over the switch.
  - The switch is stored on the device only (`shortcuts.journals` in the defaults), follows a rename or a move in the app and is asked again when a finished shortcut runs. A journal has no stable ID, so a shortcut remembers its path and has to be set again after a rename.
  - While a mark of a journal is not downloaded, or it is not known which folders are protected (see below), no journal is offered and nothing is written.
- **Parameters:** a new note goes to the chosen folder, else to the folder its template names (`folder:`), else to the Inbox; with a template the text follows as the last paragraph. A task without a note goes to `Tasks.md` of the Inbox. Folders and templates are offered by the rules for notes below; one that is gone gives an error and nothing is written.
- **Locked device:** what goes to the Inbox (Add to Inbox, Add Task without a note) and cannot be written because the vault cannot be read waits as a record in the App Group (`IntentRecords/`). The app writes it after the unlock, by the same rules for protected folders; a record that cannot be written stays, also until it is known which folders are protected. Such a record has to be made on a locked device, so its file is protected only until the first unlock after a restart; it is deleted once written. Before a note is written, the record remembers its path and the SHA-256 of its bytes, so a run after one that ended in between does not write it again, also in a protected Inbox that stays locked; another file with that name does not count. It is also deleted when its vault is removed from the app; a vault that only cannot be reached keeps its records, and one that takes the ID of its server gets them under the new ID, like the taps in the widgets and what was shared to one of its folders. Everything else says that the device has to be unlocked.
- **Time:** iOS 26 gives an intent 30 seconds (more only from iOS 27, `LongRunningIntent`). An intent waits for the vault about 15 seconds, then it says so and writes nothing. The result comes right after the write; the synchronization, the reminders and the widgets follow, so a slow server does not make a written note look like a failure that somebody repeats.
- **Notes by name (`NoteEntity`):** the list starts with the notes opened last, the search ranks like Quick Open (title, alias, path). A shortcut remembers the stable ID of the note, so it finds the note after a rename or a move; a note without an ID, or with an ID another note has too, is remembered by its path. A note that is gone gives an error, nothing is looked up by its name.
- **Never offered, opened or written:** protected notes and folders (so also journals with a lock, open or closed; the one exception is New Journal Entry, which only writes), hidden folders and the folders excluded from Spotlight (its main switch does not matter here). While it is not known which folders are protected (a mark is not downloaded or cannot be read, and its name fits no folder of the vault), no note is offered and nothing is written. A mark that is recognized by its name counts like one that was read. The rules are asked again when a finished shortcut runs.
- **Locked device:** names of notes are given only on the unlocked device, and Append to Note asks to unlock it. Add to Inbox and Add Task run on the locked device too; they say nothing about the content of the vault.
- Do zamčené složky ani zamčené poznámky záměr nikdy nezapíše prostý text.
- Pravidla (titulek z textu, řádek úkolu) jsou v `NoteIntentPlanner`, nabízené poznámky ve `VaultSession+IntentNotes.swift`, provedení ve `VaultSession+Intents.swift`, běh bez okna v `IntentVaults`; vše má testy bez systémových služeb.
- **On the Mac:**
  - An intent that shows a note uses the window the user works in, or opens the main window when the app runs without one (the icon in the menu bar only), and brings that window forward.
  - The others run in the session of a window that has the vault, else in one opened without a window. A task for `Tasks.md` that is open in another window, or in the window under the icon in the menu bar, goes through that editor, so typed text stays.
  - No record is kept for a locked device: the vault can be written while the screen is locked.
  - The Mac has no page Spotlight and no list of folders excluded from it, so only protected and hidden folders are left out (`IntentPlatform.exclusions`).
  - The buttons of task notifications still wait for a window, and there are no controls for Control Center: the Mac app has no widget extension.

## Spotlight

- Poznámky se indexují do Core Spotlight (`CSSearchableIndex`): název, prvních 500 znaků, tagy. Klik ve Spotlightu otevře poznámku.
- Vyloučené složky (nastavení) se neindexují. Celé indexování jde vypnout.
- Zamčené poznámky (soubor `.n62lock`, poznámky v zamčené složce) se neindexují a po zamčení se z indexu odeberou. Skryté a interní cesty (`.note62`) také ne.

### Stav na iOS

- Rozhodování je čistá logika `SpotlightPlanner` (co se indexuje, co se má přidat a odebrat), čtení a volání systému dělá `SpotlightSynchronizer` přes protokol `SpotlightIndexing`; Core Spotlight je jen v tenkém obalu `CoreSpotlightIndexer` v aplikaci.
- Synchronizace běží po každé změně indexu vaultu a posílá jen rozdíl (podle hashe textu, názvu a tagů).
- Stav indexu (identifikátor položky a její otisk) si aplikace pamatuje na disku (`SpotlightStateStoring`, na iOS soubor na vault v `Caches/Spotlight`), takže první běh pro vault po spuštění navazuje a pošle jen rozdíl, i u velkého vaultu. Uložený stav je úplný vždy, když existuje: před zápisem do systému se zahodí a po úspěšném konci běhu se uloží znovu. Běh přerušený ukončením aplikace nebo selháním zápisu proto stav nezanechá a další běh začne od nuly (smaže položky vaultu a založí je znovu). Stejně dopadne smazaná cache nebo jiná verze formátu. Položky mají datum expirace 90 dní (bez něj je systém po měsíci sám vyřadí) a stav si pamatuje, kdy byl vault naposledy založen od nuly: po 45 dnech od toho (při startu i za běhu) se vault založí znovu, takže nezměněná poznámka ve Spotlightu nevyprší.
- Všechny operace nad indexem jednoho vaultu (synchronizace, úklid po změně nastavení, odebrání vaultu) jdou jednou frontou, takže se nepřekrývají a otisky v paměti odpovídají tomu, co v indexu je.
- Ochrana má přednost před rychlostí: úryvek se čte před voláním systému, takže po každém běhu (i když se okno mezitím zavřelo nebo přepnul vault) se publikované položky porovnají s diskem. Poznámka, která je mezitím zamčená (`.n62lock`), v zamčené nebo vyloučené složce, smazaná nebo přejmenovaná, se z indexu odebere. Když to nejde (systém odebrání odmítne, nebo selže zápis a nezná se jeho účinek), smažou se všechny položky vaultu a další běh je založí znovu.
- Když vault ztratí poslední okno (zavření, přepnutí vaultu), projdou se všechny jeho položky v indexu, ne jen ty z posledního běhu, a odeberou se ty, jejichž poznámka je mezitím zamčená, v zamčené nebo vyloučené složce, smazaná nebo přejmenovaná. Kontrola běží mimo hlavní vlákno; vault, jehož složku nelze porovnat s diskem, se smaže celý. Dokud je okno otevřené, stačí kontrola právě zveřejněných položek a změny indexu.
- Ukončení aplikace uprostřed zápisu do systému nejde zachytit: položka může zůstat do prvního běhu vaultu po dalším spuštění, ten nemá uložený stav, a tak nejdřív smaže všechny položky vaultu. Evidence vaultů (`spotlight.vaults`) připravuje půdu pro úklid i bez otevření vaultu (#368).
- Kdy se položky vaultu uklidí (vždy přes tutéž frontu vaultu):
  - „Odebrat ze seznamu“ (`AppModel.forget`) a otevření vaultu, jehož složka už neexistuje nebo k níž aplikace ztratila přístup (záložka se nedá rozluštit): hned. Takový vault zůstává v seznamu, takže se při dalším otevření zaindexuje znovu.
  - Vypnutí Spotlightu nebo vyloučení složky v nastavení: hned, i pro zavřené vaulty (podle evidence `spotlight.vaults`).
  - Smazání nebo přesunutí složky vaultu mimo aplikaci: při prvním pokusu o otevření (viz výše), jinak nejpozději při dalším startu, kdy se smažou položky vaultů, které už nejsou v seznamu (`reconcile`).
  - Vault, který se při startu nenajde v evidenci ani v seznamu (smazané předvolby aplikace), nejde vyjmenovat, protože Core Spotlight neumí vypsat domény; jeho položky odstraní až systém při odinstalaci aplikace. Odhlášení ani reset aplikace zatím neexistují.
- Identifikátor položky je `<id vaultu>:<cesta>`, doména `com.note62.vault.<id vaultu>`. Klepnutí otevře poznámku stejnou cestou jako obnova okna (přepne vault, když je jiný).
- Nastavení (`SpotlightSettings`: zapnuto, vyloučené složky) je v `UserDefaults` (klíč `spotlight.settings`, čte a zapisuje `SpotlightSettingsStore`). Upravuje se na stránce „Spotlight“ nastavení (`SpotlightSettingsPage`, nabídka u názvu vaultu › „Settings…“): přepínač „Hledat poznámky ve Spotlightu“ a seznam vyloučených složek (přidání z výběru složek otevřeného vaultu, „Zahrnout znovu“ u každé). Nastavení platí pro všechny vaulty. Každá změna se aplikuje na aktuálně uložené nastavení (`SpotlightSettingsStore.update`) a sheet sleduje změny předvoleb, takže dvě okna na iPadu se nepřepisují. Změna se projeví hned bez restartu: vypnutí odebere položky všech vaultů z indexu, zapnutí je založí znovu, vyloučená složka o své položky přijde. Vyloučená podsložka vyloučené složky se nepřidává, nadřazená složka nahradí vyloučené podsložky.
- **Rename or move of an excluded folder in the app (#1256):** the new path is added to the excluded folders before the files move and the old one stays, because the list is shared by all vaults (see `docs/08-agent.md`, „Soukromí“). Renames outside the app are followed too (#1268).

## URL schéma a Handoff

- `note62://open?vault=<vaultID>&note=<note ID>` opens a note (used in Reminders, Calendar and from other apps; #1030). `vault` is the shared `vaultID` (`.note62/vault.json` after the server's ID was adopted, a UUID, case-insensitive): only the ID names the vault, never its name, which differs between devices (#1026). `note` is the stable ID of the note, the value of its `id` key ([02 – Stabilní ID poznámky](02-format.md)), so a link survives a rename or a move. There is no other form: older links with `id=`/`path=` or `vault=<name>` are not valid, and nothing is looked up by a path or a title. **Mac and iOS: done** (on the Mac the sandboxed and the direct version). A link to a locked note opens nothing: a locked note is not indexed and its ID is inside the encrypted file, so the app says only that no note has the ID, as for any unknown ID, and shows no text.
  - On iOS (#1136) a link waits until the window it reaches has opened its vault and restored its note. On an iPad with several windows it opens in the window that shows the vault, else in the one used last, and that window comes to the front.
  - Schéma `note62` je registrované v `Info.plist` (`CFBundleURLTypes`; iOS `Apps/Note62-iOS/Info.plist`, Mac App Store `Config/Note62-macOS-Info.plist`, přímá verze `Apps/Note62-macOS-Direct/Info.plist`). Stejné schéma používá náhled uvnitř `WKWebView` (`note62://app/…`, `note62://vault/…`); to systém nevidí a aplikace z venku přijímá **jen host `open`** a na iPhonu a iPadu odkazy rychlých akcí níže; ostatní adresy ignoruje a žádnou jinou akci neprovede.
  - The link is read by the pure function `NoteLink` (`VaultKit`): `vault` (a valid UUID) and `note` (not empty) are required, both percent-encoded (UTF-8; everything but the unreserved characters of RFC 3986 is encoded when the link is written, `+` stays a plus). The note ID is taken exactly as written (case and spelling are kept); one with a line break or control characters is refused, as are a host other than `open`, a user, a port, a path after the host, a repeated `vault` or `note` and invalid encoding. Other parameters are ignored.
  - The handler (`NoteLinkOpener`, `SharedUI`) finds the vault by `vault`, first among the vaults open in windows, then among the remembered ones. Nothing else is looked up: an ID no vault on the device has shows a notice that the vault is not known yet and should be synchronized first, without a vault name (#1026); a vault that is not open opens in a window without a vault, else in the window the user works in. The note is then found in the index of the vault by its stable ID (`VaultIndex.note(stableID:)`; a link that starts the app waits for the first run of the index) and opened the same way as a click in the tree (`VaultSession.open`). Of notes that share an ID (a copied file), the one whose vault-relative path sorts first opens. No note with the ID (or one the tree does not open) shows a notice with the ID. A link that starts the app waits until the window has restored the last vault.
  - Neplatný odkaz, vault, který zařízení zatím nezná, a neexistující poznámka ukážou v okně srozumitelné upozornění a nic jiného se neotevře. Skok na řádek úkolu zatím není: odkaz identitu ani řádek úkolu nenese.
  - Omezení: když jsou všechna okna zavřená, odkaz nové okno neotevře (otevře se přes Dock).
- **Quick actions (#1354, iPhone and iPad):** `note62://new-task` and `note62://scan` do what New Task and Scan Document of the app icon menu do ([09 – GUI](09-gui.md)). A link may come from any web page, so it only opens the screen for writing: it takes no text, a link with a path, a query or anything else is ignored, nothing is written until the person saves, and locked notes stay locked. It waits for the app to start and to open its vault like a link to a note, and a capture sheet that is open or a draft that waits is shown, not replaced. On an iPad with several windows the window that takes it comes to the front. The Mac ignores these links. There is no link for a new note: making one writes a file, which a link from any web page must not do, so the New Note button of the widget uses an App Intent that opens the app, which a web page cannot call.
- `note62://new?vault=…&folder=…&text=…`, `note62://daily`, `note62://search?q=…` – zatím nejsou (aplikace je ignoruje).
- Handoff (`NSUserActivity`): poznámka rozepsaná na Macu se nabídne na iPhonu na stejném řádku a naopak.

## Raycast (Mac)

Rozšíření pro Raycast, aby šla hlavní práce s vaultem z klávesnice bez přepnutí do Note62. Kód je v samostatném repozitáři `note62/raycast-plugin` (TypeScript, `@raycast/api`, licence MIT kvůli Raycast Store), protože má vlastní build a vydávání. Zveřejnění v Raycast Store dělá vlastník.

- **Scope of the first version** ([note62/raycast-plugin#1](https://github.com/note62/raycast-plugin/issues/1), decided by the owner on 29 December 2026):
  - **Commands:** Search Notes, New Note, New Task, Quick Capture, Tasks (complete, move to tomorrow, open), Habits (check, undo), Favorites, Recent Notes, Open Daily Note, New Journal Entry (a locked journal is never read).
  - **Widgets** (Raycast 2.16 or newer): Tasks for Today, Habits, Favorites, Recent Notes, Summary of the day, Daily Note. Raycast saves the last card of a widget to the disk, so nothing locked is ever in it. A widget changes nothing when it loads.
  - **AI tools:** search and read notes, list tasks and habits, add a note, a task and a journal entry, complete a task. Tools that write ask for a confirmation.
- **Rozhodnutí: rozšíření mluví s aplikací přes místní MCP server Note62** ([08](08-agent.md#mcp-server-v-aplikaci-mac-f7-4), `127.0.0.1`, výchozí port 47262, token v hlavičce), i když není AI. MCP je obecný protokol (JSON-RPC s pojmenovanými nástroji) a server už obsahuje všechna pravidla zápisu: historie verzí, zamčené a vyloučené složky, kontrola souběžných změn, mazání jen do koše. Vlastní rozhraní by je muselo zopakovat. Soubory vaultu ani vnitřní index rozšíření nečte (obešlo by zamčené poznámky a vyloučené složky a rozbilo by se se změnou indexu). Ukáže-li se MCP jako nedostačující (rychlost hledání při psaní, oznámení o změnách), lze pod rozšířením přístup vyměnit.
- **What the app gives it** (#1046): a named token of its own that can be removed alone, with the name in the audit log and in the version history, and the server also without an open window ([08](08-agent.md#clients-with-a-token-of-their-own-1046)). The extension reads only the structured results, which have a version and tests of their shape ([08](08-agent.md#interface-for-programs-1046)); the text for agents stays. For its journal commands the client needs the permission "Journals: Names and New Entries".
- **Předvolby rozšíření:** port a token (typ password), nic z nastavení uživatele v kódu. Když Note62 neběží, rozšíření to řekne a nabídne ho spustit; neplatný token vede na Nastavení › Agent.

## Ostatní (pozdější verze)

- Quick Note na Macu: hotové jako ikona v horní liště s plochou poznámky rychlé poznámky (#718, [09](09-gui.md#ikona-v-menubaru-mac-718)); zkratka odkudkoli je další část téhož issue.
- Služba macOS „Nová poznámka z výběru“ v kontextovém menu jiných aplikací.
- Apple Watch: seznam úkolů na dnes a diktování do Inboxu – otevřená otázka.
