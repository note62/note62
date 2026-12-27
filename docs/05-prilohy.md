# 05 – Přílohy

## Umístění a název

- Každá složka s poznámkami má vlastní podsložku `attachments/`. Nová příloha jde do `attachments/` vedle poznámky, do které se vkládá.
- Název je v celém vaultu unikátní: `<základ>-YYYY-MM-DD-HHMM.<přípona>`, např. `Ararat-2026-12-10-1530.jpg`.
  - Základ je původní název souboru bez přípony. U obrázku ze schránky nebo z fotoaparátu je to název poznámky.
  - Z názvu se odstraní znaky, které vadí v odkazech nebo na jiných systémech (`[]#^|\/:*?"<>`).
  - Pokud by název kolidoval (dvě přílohy ve stejné minutě), přidá se `-2`, `-3`.
- Protože jsou názvy unikátní, odkaz `![[Ararat-2026-12-10-1530.jpg]]` funguje bez cesty. Rozlišení podle názvu přes index najde přílohu kdekoli ve vaultu, takže i ručně přesunutá příloha dál funguje.
- Přílohy otevřené poznámky (obrázky, PDF, diagramy, ostatní soubory, i chybějící) ukazuje karta Přílohy pravého panelu ([09](09-gui.md#pravý-panel)).

## Kopie souboru zvenku

- „Zkopírovat do Inboxu“ a „Zkopírovat do…“ ([09](09-gui.md)) vezmou s poznámkou i místní soubory, na které odkazuje, pokud leží ve složce poznámky nebo pod ní. Uloží je do `attachments/` vedle kopie jako vkládaný soubor (název, jedinečnost, limity i šifrování v zamčené složce jako u vkládání) a odkazy v kopii na ně přepíšou. Soubor, na který míří víc odkazů, se zkopíruje jednou. Soubory diagramů a CSV jdou beze změny, nic neberou.
- Odkazy se hledají z tokenů a modelu `MarkdownKit` (stejný rozbor jako editor a index), ne hledáním v textu: obrázky a odkazy `[](…)`, vložení `![[…]]`, reference `![a][p]` s definicí `[p]: soubor`, odkazy přes víc řádků, závorky v cíli, obrázek v odkazu. Kód (včetně odsazeného a v citaci), komentáře a matematika se nepřepisují. Přepisuje se jen cíl podle jeho rozsahu v textu: `#stránka` za cestou a `|velikost` zůstanou, odkaz `![[…]]` dostane název kopie, ostatní relativní cestu od kopie.
- Beze změny zůstane odkaz na web, na poznámku, absolutní cestu, cestu mimo složku poznámky (`../`), soubor, který neexistuje, složku a soubor, který se nepodařilo uložit (chyba se ukáže jako u vkládání). Najednou se bere nejvýš 200 různých souborů. Rozbor a hledání souborů běží mimo hlavní vlákno a je lineární v délce poznámky; ukládání souborů jde přes `storeAttachments` jako vkládání.
- Sandbox: aplikace dostala od Finderu jen soubor, ne jeho složku. Odkazuje-li poznámka na místní soubory a složku nejde přečíst, Note62 jednou požádá o přístup ke složce (dialog výběru složky); odmítnutí zkopíruje poznámku bez souborů.

## Obrázky z internetu

Poznámka s `![](https://…)` nebo `<img src="https://…">` (typicky výstřižek z webu) ukáže nad náhledem pruh se dvěma tlačítky (#967, `RemoteImagesStrip`; náhled je jinak blokuje, viz [04](04-nahled.md)). **Stáhnout do vaultu** (`VaultSession.downloadRemoteImages`) každou různou adresu stáhne jednou a uloží ji jako přílohu stejně jako vkládaný soubor (`storeAttachments`: `attachments/` vedle poznámky, název `<základ>-YYYY-MM-DD-HHMM.<přípona>`, jedinečný ve vaultu). Základ je poslední část cesty adresy; přípona podle skutečného typu (první bajty, až potom `Content-Type`: Medium servíruje WebP pod adresou `.png`). Odkazy v poznámce se přepíšou na relativní cestu k souboru (zbytek poznámky zůstane po bajtech stejný, `alt`, titulek i `<img>` atributy se nemění); změna jde přes editor (`applyTextChange`): jeden krok zpět, uložení a historie verzí jako obvykle. Odkazy se po stažení hledají znovu v aktuálním textu, takže psaní během stahování se neztratí.

- Limity: 25 MB na obrázek (kontroluje se při příjmu bajtů) a 20 s na odpověď; bez cookies a bez cache. Obrázek, který se nestáhne (chyba, časový limit, přes limit, není obrázek), nechá svůj odkaz a nic neuloží; pruh napíše „Staženo N z M obrázků“.
- Stahují se jen obrázky zapsané v Markdownu (i přes referenci). Náhled řeší soubory vaultu jen u nich, odkaz v `<img src>` v HTML by po přepsání na lokální cestu nenašel soubor, proto HTML obrázek zůstane s vlastní adresou (počítá se do „N z M“; **Zobrazit** ho ukáže). Nabízí se jen `https`: CSP náhledu (`img-src`) nepovolí `http`, takže by obrázek zůstal zablokovaný i po „Zobrazit“; poznámka jen s `http` obrázky pruh nemá. Najdou se i obrázky, jejichž cíl je na jiném řádku než `](` (`inlineDestinations(includingExternal:)`). Adresa se bere tak, jak ji čte náhled (znakové reference a escapy rozbalené).
- Soubor otevřený zvenčí (karta externího souboru) a zamčená poznámka: **Stáhnout do vaultu** se nenabízí (jen **Zobrazit**); soubory se tam tedy nikdy neukládají čitelné.
- Síť se použije jen po kliknutí. Testy používají falešný přenos (`RemoteImageTransport`), žádnou skutečnou síť.

## Přesun poznámky

- Přesune-li se poznámka do jiné složky, přílohy, na které odkazuje **jen ona**, se přesunou do `attachments/` cílové složky.
- Cíl je `attachments/<původní název>`. Existuje-li tam už soubor stejného jména (nebo by tam dvě přílohy skončily pod jedním jménem), příloha zůstane na místě a plán to ohlásí varováním; odkaz se přepíše tak, aby mířil na místo, kde příloha je.
- Přesouvá-li se celá složka, přílohy v ní jdou s ní a jinak se neřeší. Přejmenování poznámky ve stejné složce přílohy nepřesouvá.
- Přílohy, na které odkazují i jiné poznámky, zůstanou na místě. Odkazy fungují dál, protože jsou podle názvu.
- Smazání poznámky nabídne smazat i přílohy, na které nikdo jiný neodkazuje (do koše systému / koše vaultu, viz [06](06-sync.md)).

## Vkládání

| Zdroj | Výsledek |
| --- | --- |
| Schránka (obrázek) | PNG, nebo HEIC → JPEG (nastavení: zachovat HEIC / převést) |
| Přetažení souboru | kopie souboru, originál zůstane |
| iOS fotoaparát / Fotky | `PHPickerViewController`, JPEG, volitelně zmenšení na max. 2560 px |
| Skenování dokumentu (iOS) | `VNDocumentCameraViewController` → PDF |
| Hlasová poznámka (iOS) | `.m4a` (AAC, mono) jako příloha nové poznámky v Inboxu, pod odkazem přepis z `SFSpeechRecognizer` jen v zařízení; bez přepisu jen nahrávka, viz [09](09-gui.md) a [17](17-hledani-a-ai.md) |
| Kresba | `.sketch.png`, viz Kresby níže |
| Share extension | viz [10](10-integrace.md) |

- Otevření přílohy z odkazu v poznámce: na Macu obrázek a PDF v okně, ostatní v systému; na iOS systémový Quick Look (`.quickLookPreview`), tedy i přehrání `.m4a`. Co se otevře, rozhoduje `VaultSession.attachmentOpening(for:)` ve `SharedUI`: chybějící soubor a cesta, která není příloha, hlásí „příloha už ve vaultu není“, zamčený soubor (`.md.n62lock`) se systému nepředává a aplikace to řekne. On iOS a protected attachment (`photo.jpg.n62lock`) never goes to Quick Look either: a sheet shows a picture or a PDF decrypted in memory (zoomable, no share, no temporary file), says that the notes must be unlocked when they are locked, and does not open any other kind of file.
- Volba „Odstranit EXIF polohu“ ve výchozím stavu zapnutá (fotky ve vaultu se synchronizují a sdílí).

**Inserting into the open note on iOS (#1130).** The image button of the bar above the keyboard and the command "Attachment…" of the slash menu open one choice: Choose from Library (several photos), Take Photo (when there is a camera), Scan Document (when the device can) and Choose File… (the Files app, several files). Pasting an image or a file and dropping one into the editor saves it too. Storing is the shared code of the Mac and of quick capture (`VaultSession.storeAttachments`, then `insertAttachments` puts the links at the caret as one step of undo).

- A scan of quick capture waits on the device while the app asks where it goes (#1292, [09](09-gui.md)): it is kept like an unfinished drawing (`ScanDrafts`, Application Support with complete file protection, never in the vault). When the system ends the app, or the user chooses to save it later because the vault cannot be written, it becomes a new note of the Inbox at the next opening of the vault, and the app says so.
- A photo from the library, the camera or the pasteboard is named after the note; JPEG, PNG and GIF stay as they are, anything else (HEIC) becomes JPEG. A scan is one PDF. A picked or dropped file keeps its name. Downscaling and removing the location are not done yet (as in quick capture).
- Files picked in the Files app ask "page or link" like on the Mac (`AttachmentInsertPreference`); everything else goes into the page.
- The note is remembered when the picker opens (for paste and drop when they happen). The links go to the caret as it is when the file is ready. If another note is open by then, nothing is written into a note that is not open: what still exists elsewhere (library, Files, pasteboard, drop) is not stored and the app says so; a photo from the camera or a scan is saved as a new note in the Inbox, as quick capture does, and the app says where (provisional, the owner has not decided yet).
- A protected note and a note in a protected folder take photos, pictures, scans and files too (#1393); each is encrypted before it is written (`name.n62lock`, the public key is enough). No working copy is made for them: a file of the Files app or a pasted one is read into memory, and one over 50 MB is refused before it is read. The editor of the Mac takes none in a protected note yet. When a photo or a scan is ready after its protected note was closed or locked, it is stored encrypted and a new protected note with its link is made next to the original one (`<note> – Photo.md.n62lock`); the public key is enough and the app says where it went.

## Kresby (Apple Pencil)

iPhone and iPad (#1181). The Mac shows a drawing as the picture it is; drawing there is not there.

- **New Drawing** is in the choice "Add Attachment" (the image button of the bar above the keyboard, the command "Attachment…" of the slash menu). It opens a canvas (`PKCanvasView` with the system tool picker; Pencil and finger). Done stores the file as `Drawing-YYYY-MM-DD-HHMM.sketch.png` (the base is localized, `Kresba` in Czech) with the shared code of attachments and puts `![[…]]` at the caret. It follows the rules of a photo of the camera, since it exists nowhere else: for a note that was closed meanwhile it goes into a new note of the Inbox, and a protected note takes none. An empty drawing is not stored; Cancel asks only when something was drawn.
- **A drawing as a note of its own (#1293):** New Drawing is also in the menu of New Note (the long press on the iPhone, the “+” of the lists of the iPad, and as an accessibility action). Done makes a new note named “Drawing” with the drawing in it, in the folder where New Note would make one, and opens it. An empty drawing makes nothing. A protected folder takes none and the app says why, before the canvas opens and again at Done. An unfinished one is kept like any other drawing and comes back as a new note of the Inbox.
- **Format:** one PNG file with the data of the drawing (`PKDrawing`) in its own chunk `ndRw` (ancillary, private, safe to copy, with CRC) before `IEND`: one byte with the version of the format (1), then the data. `VaultKit.DrawingFile` reads and writes it without PencilKit. A file without the chunk, cut, damaged, with a wrong CRC, an unreasonable length or a newer version is a plain picture. Other apps (GitHub, browsers) show the picture. An app that saves the picture again may drop the chunk; the file then stays a picture.
- **Background:** the picture is opaque white with the inks of the light look, with a margin of 16 points around the strokes, so it reads the same in the light and the dark look and in other apps. The canvas is white in both looks too. The picture has two pixels per point, at most 4096 pixels on the longer side.
- **Editing:** a tap on a drawing in the preview opens the canvas with its strokes; a tap on any other picture does what it did. Done replaces the same file atomically, only while it still has the bytes that were opened (`Vault.replaceFile`), and the preview reads it again. When it changed or disappeared meanwhile, the drawing is saved as a new file beside it (`…-2.sketch.png`) and linked on its own line right behind the embed that was tapped, in the note it was opened from; the other version and its embed stay, and a message says that both are in the note. Inside a list item or a quote the link stays in it, behind a table it goes under the table. Without the embed (also one tapped in an embedded note) it goes to the end of the note. A note that was moved or renamed meanwhile is followed to its new place; for a note that was closed, deleted or cannot be written the link goes into a new note of the Inbox. A note that was protected meanwhile takes nothing: no plain copy is written and the canvas stays with the message. A drawing with everything erased is not written.
- **Protected notes (#1393):** a drawing of an open protected note is stored and rewritten encrypted; it is opened for editing only while the notes are unlocked and is decrypted in memory, and Done works also when they were locked meanwhile (the public key is enough). Its unfinished copy is written encrypted and stays on the device; what the app offers for it at the next start is open in #1393. The link of a second version of a protected drawing goes only into the open note, never into the Inbox. New Drawing as a note of its own is still refused in a protected folder, and a readable drawing shown in a protected note is not edited.
- **Unfinished drawing:** the canvas stays while the app is in the background and when the protected notes are locked. In the background a copy is also kept in the Application Support of the app (never in the vault), because the system may end the app; the next start stores it as a new note of the Inbox and says so. The same copy is kept when the window shows another vault (a link, Spotlight), which closes the canvas; it is stored as soon as its vault is shown again, without a restart. A draft that is still on a canvas is not taken.
- **Size and integrity** (synthetic drawings of wavy strokes of 60 points, measured on macOS): 1 stroke 11 KB (10 KB without the data), 20 strokes 197 KB (180 KB), 200 strokes 692 KB (520 KB). The data adds at most about a third, so one file is kept (the alternative was a `.pkdrawing` file beside the PNG). The bytes are unchanged by storing an attachment and by synchronization, encrypted or not (tests).
- Recognized handwriting is not indexed (planned: OCR, see [17](17-hledani-a-ai.md)).

## Zobrazení

- Obrázky včetně SVG v náhledu inline. SVG přes `<img>`, aby se nespouštěly skripty uvnitř SVG.
- Klik na obrázek v náhledu ho otevře přes celé okno (Quick Look na Macu, `QLPreviewController` na iOS).
- PDF: v náhledu první stránka nebo stránka z `#page=N` jako obrázek. Klik otevře plný prohlížeč `PDFView` (PDFKit) v kartě s hledáním a miniaturami.
- Ostatní soubory (zip, docx …) jako karta s ikonou, názvem a velikostí, klik otevře Quick Look.

## Soubory diagramů

Soubory s příponou `.mermaid`, `.mmd` (Mermaid) a `.puml`, `.plantuml` (PlantUML), bez ohledu na velikost písmen, jsou **soubory diagramů** (`VaultKit.DiagramFile`). Pro vault, index a synchronizaci jsou to přílohy: přejmenování, přesun, koš, vyloučené složky a synchronizace se chovají jako u ostatních souborů a refaktor odkazů je bere jako přílohy. Na rozdíl od ostatních příloh se **otevřou v záložce v editoru** jako prostý text se zvýrazněním syntaxe Mermaid a PlantUML ([03](03-editor.md)) a vykreslí se v náhledu jako jeden diagram ([04](04-nahled.md)). Nejsou to poznámky: neindexuje se z nich nic (žádné tagy, vlastnosti, zpětné odkazy ani úkoly), karty Odkazy, Přílohy, Osnova, Poznámka a Tagy píšou „Platí jen pro poznámky“ a „Nepoužité přílohy“ je nenabídne ke smazání jen proto, že na ně nic neodkazuje. Ve stromu mají vlastní ikonu, v záložce a v drobečkové navigaci název včetně přípony (`tok.puml` a `tok.mmd` jsou dva soubory). Najdou se rychlým otevřením (⌘O) podle názvu.

**Zamčené složky:** šifrují se jen poznámky `.md` (viz [16](16-zamcene-poznamky.md): přílohy zůstávají nešifrované), takže soubor diagramu v zamčené složce zůstane v prostém textu, jako každá jiná příloha. Přípona `.n62lock` za příponou diagramu z něj diagram neudělá.

**Vložení a odkaz:** `![[tok.puml]]` vykreslí v náhledu poznámky diagram ze souboru ([04](04-nahled.md)), `[[tok.puml]]` je odkaz, který soubor otevře v editoru. Přípona se píše vždy (`MarkdownKit` pozná jako přípony diagramu i `.mermaid` a `.plantuml`, delší než šest znaků; běžné názvy poznámek s tečkou, `Verze 1.2`, zůstávají poznámkami). Odkaz se rozlišuje podle názvu jako u jiných příloh (nejbližší složka vyhrává) a není „nevyřešený“. Přejmenování a přesun souboru diagramu přepíšou odkazy i vložení ve všech poznámkách stejně jako u ostatních příloh. Chybějící soubor je nenalezené vložení.

**Nový diagram:** Soubor › „Nový diagram“ (Mermaid, PlantUML), kontextová nabídka složky ve stromu a paleta příkazů založí v aktuální složce (složka vybrané položky) soubor `Untitled.mermaid` nebo `Untitled.puml` (při kolizi `Untitled 2…`, nic se nepřepíše) s minimální kostrou (`flowchart TD` s dvěma uzly, `@startuml` s jednou zprávou `@enduml`) a otevře ho v editoru. V zamčené složce se soubor zapíše nešifrovaný jako každá příloha.

**Stav:** hotové na Macu i na iPhonu a iPadu ([09](09-gui.md#diagrams-and-data-files-on-iphone-and-ipad-1164)). Kopie při konfliktu uložení si ponechá příponu diagramu (`tok (local copy).puml`); `LockedNoteName.stem` vrací u diagramu celou cestu s příponou.

## Soubory CSV

Soubor `.csv` (bez ohledu na velikost písmen) je pro vault, index a synchronizaci příloha stejně jako soubor diagramu a stejně se **otevře v záložce v editoru** jako prostý text, bez zvýraznění. Náhled ho vykreslí jako tabulku ([22](22-tabulky.md#soubor-csv-ve-vaultu)); přepínač Editor / Vedle sebe / Náhled funguje jako u poznámky. V editoru nejsou odkazy, tagy ani přílohy a z CSV se nic neindexuje. Ve stromu má ikonu tabulky, v záložce a v drobečkové navigaci název včetně přípony, najde se rychlým otevřením (⌘O) a jde ho přidat k oblíbeným. Export poznámky (HTML, PDF, DOCX) se pro CSV nenabízí. Jen Mac, na iOS zůstává CSV přílohou.

## Soubory JSON, YAML, XML a HTML

Soubory `.json`, `.yaml`, `.yml`, `.xml`, `.html` a `.htm` (bez ohledu na velikost písmen, `VaultKit.DataFile`, #832) jsou data, ne poznámky. Pro vault, index a synchronizaci jsou to přílohy jako soubor diagramu a CSV a **otevřou se v záložce v editoru** jako prostý text. Editor je editor kódu: zvýrazňuje syntaxi jazyka (klíče, řetězce, čísla, klíčová slova, komentáře YAML, značky, atributy a komentáře XML), nezná odkazy, úkoly, štítky, přílohy ani slash menu, klávesa Tab odsadí mezerami a čísla řádků se řídí nastavením. Ukládá se jako u poznámky (automaticky, synchronizace, historie verzí). Přepínač Editor / Vedle sebe / Náhled funguje jako u poznámky. Ukládá se přesně to, co je v editoru: na rozdíl od poznámky (ta končí právě jedním koncem řádku) se u souboru JSON, YAML a XML nic na konci neořezává ani nepřidává (`NoteText.normalized(_:at:)`, v YAML by ořez změnil hodnotu blokového skaláru `|+` a `>+` na konci souboru); BOM a konce řádků se řídí jako u poznámky. Z těchto souborů se nic neindexuje. Ve stromu mají ikonu souboru s JSON, s kódem, s XML, respektive s HTML (`AppIcon.fileJson`, `fileCode`, `codeXml`, `globe`), v záložce a v drobečkové navigaci název včetně přípony, najdou se rychlým otevřením (⌘O) a jdou přidat k oblíbeným. Jen Mac, na iOS zůstávají přílohami.

**Náhled** je sbalitelný obarvený strom (`MarkdownKit.DataTree`, `DataTreeHTML`): objekty `{n}`, pole `[n]`, klíče, řetězce, čísla a `true`/`false`/`null` mají každé svou barvu z motivu (`--n62-text`, `--n62-accent`, `--n62-danger`, `--n62-text-muted`), kliknutí na řádek ho sbalí nebo rozbalí (`<details>`, stránka nepotřebuje skript ani nový webový balík). JSON čte vlastní přísný čtenář (pořadí klíčů i text čísel zůstanou, chyba má číslo řádku), YAML Yams (alias se rozbalí, počet hodnot je omezený). Soubor YAML s více dokumenty (`---`) ukáže každý dokument zvlášť pod nadpisem „Dokument N“. Aby velký soubor nezamrzl: první dvě úrovně jsou rozbalené, hlubší sbalené, kontejner ukáže všechny položky (strop 5000, nad ním „… a dalších N“), celý strom včetně sbalených částí má strop 40 000 řádků (soubor o stovkách KB se vejde celý, #966), řetězec delší než 240 znaků je na řádku zkrácený a kliknutím se rozbalí na celý text (nejvýš 100 000 znaků, všechny rozbalitelné řetězce souboru dohromady nejvýš 2 000 000 znaků, aby alias YAML na dlouhý řetězec nenafoukl stránku; zbytek se jen zkrátí) a strom se staví jen pro soubor do 5 MiB (`DataTreeHTML.maxBytes`; změřeno v release: čtení JSONu 5 MB ≈ 0,1 s, 20 MB ≈ 0,5 s, strom má vždy nejvýš 40 000 řádků, takže stránka ho vykreslí stejně rychle bez ohledu na velikost souboru). **Zdroj místo stromu** (#876) se ukáže u souboru nad tento limit (pod pruhem „Soubor je příliš velký pro strom, zobrazuje se zdroj“) a u souboru s chybou (pod pruhem s chybou). Stránka nemá zvýrazňovač, proto zdroj do 1 MiB (`maxColoredBytes`) staví `DataTreeHTML.source` jako blok `<pre>` s obarvenými prvky (klíče, řetězce, čísla, `true`/`false`/`null`, u YAML i komentáře; barvy jako ve stromu), větší zdroj je prostý blok kódu. Odsazení každého řádku zůstane, jak je v souboru. Dřív se zlomilo, protože JSON smí v řetězci obsahovat nezměněné U+2028, U+2029 a U+0085 a WebKit v bloku kódu zlomí řádek i tam, takže pokračování řádku začalo v prvním sloupci; tyto znaky zdroj v náhledu ukáže jako „⏎“ (soubor se nemění).

**Náhled XML** je obarvený zdroj s odsazením souboru (`MarkdownKit.DataXMLHTML`, barvy motivu: značky, atributy, hodnoty, komentáře), strom zatím ne. Správnost čte `XMLParser` (`MarkdownKit.DataXML`, entity a externí DTD se nenačítají): chyba ukáže stejný pruh „Chyba na řádku N: …“ nad zdrojem a soubor jde i tak uložit; zdroj pod pruhem má `data-line` posunuté o pruh jako zdroj JSON. Soubor nad 5 MiB se ukáže bez kontroly pod upozorněním, nad 1 MiB bez obarvení.

**Náhled HTML** je obarvený zdroj jako u XML (chybu nehlásí) a přepínač **Zdroj / Vykreslit**, který stránku ukáže bez skriptu a bez sítě; podrobně v [04](04-nahled.md).

**Chyba syntaxe:** soubor, který nejde rozparsovat, má v náhledu nahoře pruh „Chyba na řádku N: …“ a pod ním zdroj jako blok kódu. Editor zůstává použitelný, soubor jde i tak uložit.

**Zformátovat JSON** (menu Úpravy a paleta, jen pro otevřený soubor JSON): přepíše text s odsazením 2 mezery. Pořadí klíčů, zápis řetězců (i escape sekvence) a čísel zůstane, mění se jen bílé znaky mezi tokeny. Jde to jako jedna úprava uživatele, takže ho vrátí Undo. Neplatný JSON se nezmění a příkaz ukáže chybu s řádkem.

**Hledání:** fulltextové hledání bere i obsah souborů JSON, YAML, XML a HTML (`.json`, `.yaml`, `.yml`, `.xml`, `.html`, `.htm`); výsledek se otevře v záložce souboru. Do odkazů, úkolů a štítků tyto soubory nepatří (viz [17](17-hledani-a-ai.md)).

Zatím chybí (další část #832): registrace typů pro „Otevřít v“ ve Finderu.

## Správa příloh

- Příkaz „Nepoužité přílohy“: seznam příloh, na které neodkazuje žádná poznámka, s možností smazat. Se zamčenými poznámkami ve vaultu jen po odemknutí, viz [16](16-zamcene-poznamky.md).
- V levém panelu jsou složky `attachments/` ve výchozím stavu skryté (nastavení: zobrazit). Zobrazená složka se ve stromu na Macu jmenuje „Přílohy“ (en „Attachments“) a má ikonu sponky (Lucide `paperclip`; `folder-paperclip` v použité verzi Lucide 1.91 není); jen zobrazení (`TreeItem.treeTitle`), na disku, v odkazech, cestách i synchronizaci zůstává `attachments`. Platí pro složku přesně toho jména (ne `Attachments` ani soubor), v dialogu přejmenování je skutečný název. Řazení je beze změny, podle skutečného jména.
- Velké soubory: varování nad 50 MB (synchronizace na mobilních datech). Limity služeb viz [06](06-sync.md).
