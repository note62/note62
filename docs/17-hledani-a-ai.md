# 17 – Hledání a AI v zařízení

Všechno v této části běží **přímo v zařízení**, zdarma a bez odesílání dat. Doplňuje agenta (08), který pro náročnější úlohy používá API nebo CLI agenty.

## AI v zařízení (Apple Foundation Models)

- Framework Foundation Models dává aplikacím přístup k jazykovému modelu Apple Intelligence přímo v zařízení (iOS/iPadOS/macOS 26 a novější, jen zařízení s Apple Intelligence). Bez API klíče, offline, zdarma.
- Note62 má minimum macOS 15 / iOS 18, funkce se tedy zobrazí jen tam, kde je model dostupný (`SystemLanguageModel.default.availability`). Jinde se nabídne API (08).
- **Použití:**

| Akce | Kde |
| --- | --- |
| Shrnout poznámku nebo výběr | panel agenta, kontextové menu |
| Převést text na úkoly | výběr → seznam úkolů v našem formátu (strukturovaný výstup – guided generation – rovnou do `Task` typů `TasksKit`) |
| Navrhnout tagy a název | nová poznámka, Share extension (clip) |
| Opravit pravopis a styl, přeformulovat | výběr v editoru |
| Vyčistit přepis hlasové poznámky | po přepisu (viz níže) |
| Zeptat se na aktuální poznámku | panel agenta, poskytovatel „Apple (v zařízení)“ |

- Model je malý a má omezený kontext (neověřeno, kolik přesně; řádově tisíce tokenů). Na práci s celým vaultem nestačí – na to je sémantické hledání + výběr relevantních úryvků, případně API.
- **Neověřeno:** kvalita a podpora češtiny v modelu Apple Intelligence. Ověřit prototypem; pokud čeština nebude podporovaná, funkce se pro český text nenabídne.
- **Stav (Mac, macOS 27.2, Xcode SDK 27.2):** `SystemLanguageModel.default.supportsLocale(cs)` vrací `false`, `en` `true`; na testovacím Macu byl model „ještě se stahuje“ (`modelNotReady`), takže skutečná odpověď ověřená nebyla. Čeští uživatelé tedy dostanou záložního poskytovatele, dokud systém češtinu nepřidá (kontrola je za běhu, nic se nevypíná natvrdo).
- **Implementace (Mac):** rychlé akce shrnout, přeložit, opravit pravopis, převést na úkoly a vysvětlit nad výběrem a nad poznámkou, viz [08](08-agent.md#ai-v-zařízení). Převod na úkoly zatím nepoužívá guided generation do typů `TasksKit`: odpověď je text a řádky se upraví do tvaru `- [ ] …` (guided generation je na později). Návrh tagů a názvu, čištění přepisu a iOS zatím nejsou.

## Sémantické hledání

Hledání podle významu: „co jsem psal o opravě kola“ najde poznámku „Servis – výměna řetězu“, i když slova nesedí.

**Stav (F7-6, Mac):** hotové v `IndexKit`, v nástroji `search_notes` (režim `semantic`) a v hledání ⌘K na Macu. iOS zatím ne (zapnutí a „přednostně při nabíjení“ přijde zvlášť). Vše běží v zařízení, nic se neposílá ven a nic se nestahuje.

- **Model (rozhodnuto prototypem):** `NLContextualEmbedding` z frameworku NaturalLanguage, skript `latin` (čeština, angličtina, němčina, slovenština, polština a další; na testovacím Macu měl model 512 rozměrů a podporoval `cs`). Vektor textu je průměr vektorů tokenů, normalizovaný na délku 1. Model je součást systému a nic se pro něj nestahuje: `SystemTextEmbedder()` vrací `nil`, když na zařízení nejsou jeho zdroje (`hasAvailableAssets`), a hledání pak zůstane fulltextové. `requestAssets` se nevolá, protože by stahovalo ze sítě. Varianta s modelem v Core ML se nezačala (nebyla potřeba, model systému v češtině rozlišuje související a nesouvisející text); `NLEmbedding` (statické větné vektory) čeština nemá.
- **Kvalita (neověřeno do hloubky):** na krátkých českých větách řadí související text před nesouvisející, ale rozdíly mezi kosiny jsou malé (řádově 0,87 proti 0,78). Proto se výsledky spojují podle pořadí, ne podle skóre (viz hybridní řazení). Víc než ověření na malém vzorku (test se skutečným modelem v `IndexKitTests`) nebylo měřeno; nechtěné výsledky u dotazů bez shody zůstávají (hledání vždy vrátí nejbližší úseky).
- **Úseky:** poznámka se rozdělí na úseky podle nadpisů; sekce delší než 700 znaků se řeže po odstavcích, pak po větách a slovech. Limit je 700 znaků a ne „cca 500 tokenů“, protože model čte nejvýš 256 tokenů a zbytek tiše zahodí (česky vychází asi 2,8 znaku na token). Frontmatter se do úseků nedává; značky Markdownu (odrážky, políčka úkolů, odkazy, zvýraznění, vložení `![[…]]`, komentáře `%%`) se před embeddingem odstraní. Embeduje se název poznámky, cesta nadpisů a text úseku.
- **Úložiště:** tabulky `chunks` (úseky včetně textu) a `chunk_vectors` (jeden vektor na úsek) v indexu, viz [01](01-architektura.md). Vektor je BLOB: 4 B měřítka (Float32) a 1 B na složku (Int8, `round(hodnota / měřítko)`). Původně se počítalo s Float32; měřením vyšlo, že řádek 2 KB (512 × Float32) zabere víc než půl stránky SQLite (4 KB), takže každý vektor skončí na vlastní stránce a vektory zabírají dvojnásobek (32 000 úseků: 125 MiB místo 62 MiB). Int8 dává 516 B na řádek (7 na stránku), chyba kosinu je pod 0,01 a pořadí se nemění. Model vektorů je v `meta.embeddingModel` (`apple.nl-contextual.latin.<id modelu>.r<revize>`); když se liší od modelu zařízení, vektory se zahodí a spočítají znovu.
- **Přírůstkově:** úseky vznikají spolu s poznámkou (při indexaci, levně), vektory počítá `IndexEnricher` na pozadí (`Task` s nízkou prioritou). Změní-li se poznámka, vektor zůstane u každého úseku, jehož text (hash názvu, nadpisu a textu) se nezměnil, takže úprava jednoho odstavce znamená jeden nový vektor. Zrušená práce se při dalším běhu doplní. Úsek, který model nezvládne, se přeskočí a neblokuje ostatní. Hledání funguje s tím, co je spočítané; poznámka bez vektorů se najde fulltextem.
- **Hledání:** hrubou silou přes všechny vektory (`VaultIndex.semanticSearch`): kosinus dotazu a každého úseku (Accelerate `vDSP` na Apple, smyčka jinde), na poznámku se bere nejlepší úsek. Měření viz níže.
- **Hybridní řazení:** `VaultIndex.hybridSearch` spojí seznamy fulltextu (FTS5), sémantického hledání a textu příloh pomocí Reciprocal Rank Fusion (`Σ 1 / (60 + pořadí)`). Poznámka, kterou najdou obě hledání, je výš. U každého výsledku je ukázka (fulltext má přednost před textem přílohy a ten před významem), u významu i řádek úseku, kam aplikace skočí. Režimy: `hybrid` (výchozí), `exact` (fulltext a příloh) a `semantic` (jen význam).
- **Úryvek ve fulltextu:** u poznámky do 16 KB ho dává `snippet()` z FTS5. U delších ho počítá `SnippetBuilder`: okno 16 slov kolem první shody, u víc slov v dotazu okno s nejvíc z nich (čte nejvýš 10 000 slov), protože `snippet()` nad poznámkou 1 MB trvá sekundy (#225, viz [21](21-overeni-pred-zkusebnim-provozem.md)). Výběr nalezených poznámek a jejich pořadí tím není dotčen. Builder dělí a skládá slova jako `unicode61 remove_diacritics 2` (slovo tvoří písmena, číslice a znaménka z diakritické sady SQLite, ta se zahazují za jakýmkoli písmem; ostatní znaménka, třeba v dévanágarí, slova dělí; malá písmena, akcenty se sundají z latinských předložených písmen, `й` ≠ `и`, `ß` ≠ `ss`), ale SQLite má vlastní tabulku latinských rozsahů; u znaků mimo ni se může zvýraznění od FTS5 výjimečně lišit. Zvýraznění je jen ozdoba, rozhoduje FTS5.
- **Mac:** ⌘K hledá hybridně; v patičce je přepínač „Kombinovaně / Přesně / Podle významu“ (jen když je model k dispozici; vypne-li se model při otevřeném hledání, řazení „Podle významu“ se vrátí na Kombinovaně). Při práci na pozadí patička ukáže „Indexuji význam a přílohy…“. Nastavení › Vault: „Hledat podle významu a v obrázcích a PDF“ (výchozí zapnuto, platí hned; vypnutí smaže vektory a přečtený text příloh z indexu a z jeho souborů, zapnutí je spočítá znovu; vault otevřený s vypnutou funkcí odstraní, co po dřívějším běhu zbylo, a MCP server vypnutí sleduje a `semantic` odmítá).
- **Pro agenta:** MCP nástroj `search_notes` má režim `semantic` (hybridní řazení, skrytá a vyloučená místa jako u fulltextu, včetně textu příloh z vyloučených složek; seznam je nejvýš 1 000 nejlepších poznámek, aby stránkování bylo stabilní). Hostitel bez modelu odmítne `semantic` srozumitelnou chybou („Semantic search is not available on this server: it has no embedding model. Use mode 'fulltext'.“), aby agent věděl, že hledá jinak, než chtěl.
- **Headless:** `note62d` na Linuxu nemá NaturalLanguage ani Vision, `SystemServices.makeEmbedder()` vrací `nil`, `semantic` se odmítne chybou výše a fulltext funguje jako dosud. Varianta s ONNX Runtime (stejný model na všech platformách) je mimo tuto změnu. Vektory se mezi zařízeními nesynchronizují, každé si je spočítá samo; v indexu je ID modelu.
- **Zamčené poznámky** (16) se do sémantického indexu nedostanou: `.md.n62lock` není poznámka, takže z něj nevznikají úseky. Když se poznámka zamkne, zmizí z indexu a její úseky a vektory odejdou s ní (`ON DELETE CASCADE`); `scrub()` pak vyčistí i soubory indexu.

### Měření (F7-6)

Mac s Apple Silicon, release, `Tools/gen-vault --count 10000 --seed 1`, `index-bench --semantic` (`swift run -c release --package-path Packages/IndexKit index-bench <vault> --semantic [sekundy]`):

| | před (main) | po |
| --- | --- | --- |
| Indexace 10 000 poznámek od nuly | 7,6 s | 8,0 až 8,3 s (přibyly úseky) |
| Změna jedné poznámky | 8,1 ms | 8,1 ms |
| Velikost indexu bez vektorů | 38 MiB | 46 MiB (32 201 úseků s textem) |
| Vektory pro všech 32 201 úseků | – | +14 MiB (index 60 MiB) |
| Vektory v systémovém modelu | – | asi 50 úseků/s, celý vault asi 11 min na pozadí |
| Sémantické hledání (hrubá síla, 32 201 vektorů) | – | asi 22 ms |
| Hybridní hledání (fulltext + význam + přílohy) | – | 23 až 34 ms |

Hrubá síla je pro osobní vault dost rychlá, rozšíření pro vektorové hledání nebylo potřeba. Celý vault se na pozadí zpracovává minuty, ale fulltext je k dispozici hned a hledání funguje i s rozpracovanými vektory.

## OCR obrázků a PDF

**Stav (F7-6, Mac):** hotové v `IndexKit` (`IndexEnricher`, `SystemAttachmentTextExtractor`), výsledky jsou v hledání ⌘K a v `search_notes` (`mode: semantic`).

- Text z obrázků (screenshoty, fotky tabulí a dokumentů) a ze skenovaných PDF se rozpozná frameworkem Vision (`VNRecognizeTextRequest`, přesná úroveň, jazyk se pozná automaticky) a uloží do indexu (tabulka `attachment_text` + FTS5 `attachment_fts`).
- PDF: nejdřív textová vrstva přes PDFKit; stránka bez textu se vykreslí (delší strana 2 000 px) a rozpozná se (nejvýš 50 takových stránek na PDF, nejvýš 120 s na soubor). Čte se jen to, co je v indexu jako `image` nebo `pdf`; obrázek se dekóduje jako miniatura (největší strana 4 096 px) a obrázky nad 200 Mpx se nečtou; před čtením souboru se do indexu zapíše značka `pending:<běh>:<pokus>`. Značku zrušeného úkolu (stejný běh procesu) zbytek fronty vrátí zpět, takže zavření vaultu během čtení dlouhého PDF ho nevyřadí; značka jiného běhu znamená, že proces při čtení zemřel: soubor dostane ještě jeden pokus a po druhém pádu se zapíše jako soubor bez textu, takže ho nečte donekonečna a neshodí aplikaci při každém otevření; soubory nad 64 MiB se přeskočí a zapíšou se jako soubory bez textu.
- Soubor se čte jednou: řádek v `attachment_text` (i s prázdným textem) si pamatuje mtime a velikost, takže se znovu čte, až když se soubor změní. Když se příloha změní nebo zmizí, její text zmizí z indexu hned při indexaci, ne až po novém čtení.
- `VaultIndex.searchAttachments` vrací přílohu se zvýrazněným místem a poznámkami, které ji používají (odkaz nebo vložení podle cesty). `hybridSearch` z toho dělá výsledky poznámek: poznámka s přílohou, v jejímž textu je hledané slovo, má ukázku z přílohy a v aplikaci řádek s názvem přílohy. Příloha, kterou nepoužívá žádná poznámka, se v seznamu poznámek neukáže (nemá se kam otevřít).
- **Zamčené poznámky a přílohy:** čtou se jen přílohy, na které odkazuje aspoň jedna poznámka v indexu (`links`). Zamčená poznámka v indexu není, takže příloha, kterou používá jen ona, se nečte, a když poznámku někdo zamkne, text její přílohy zmizí ve stejné transakci, ve které indexer poznámku odebere (`IndexReport.attachmentTextRemoved`, nezávisle na tom, zda běží čtení příloh), a hned po ní proběhne `scrub()`, takže text neleží ani v souborech indexu. Příloha, kterou používá i jiná, odemčená poznámka, se čte dál. Přílohy se při zamčení poznámky zatím nešifrují (to je #195): příloha zamčené poznámky je zatím obyčejný soubor, a když ji žádná jiná poznámka nepoužívá, její text se z indexu nečte ani nehledá.
- Běží na pozadí stejným úkolem jako vektory (nízká priorita), na iOS přednostně při nabíjení (zatím jen Mac). Volitelně vypnout: Nastavení › Vault (platí hned, viz výše).
- **Čeština:** `VNRecognizeTextRequest.supportedRecognitionLanguages()` na testovacím Macu (macOS 27.2) obsahuje `cs-CZ`; seznam se mezi verzemi systému mění. Test rozpoznávání používá anglický text (spolehlivě čitelný vyrobený obrázek), češtinu na skutečných fotkách neověřoval.
- První použití Vision na stroji může trvat desítky vteřin (systém připravuje model); další rozpoznání obrázku nebo stránky trvá desetiny sekundy. Testy skutečných modelů proto běží jen s `NOTE62_SYSTEM_TESTS=1` (a jeden po druhém), CI je přeskočí.
- Rozpoznaný text se nepíše do souborů (vault zůstává čistý), jen do indexu.

## Hlasové poznámky

- **Nahrání:** tlačítko v liště nad klávesnicí (iOS), v menu (Mac), widget a ovládací prvek v Control Center, Akční tlačítko na iPhonu → nahrávání do Inboxu.
- Zvuk se uloží jako příloha `Hlasová poznámka-YYYY-MM-DD-HHMM.m4a` (AAC) a do poznámky se vloží `![[…m4a]]`. V náhledu je přehrávač s posuvníkem a rychlostí přehrávání.
- **Přepis v zařízení:** SpeechAnalyzer (iOS/macOS 26), na starších systémech `SFSpeechRecognizer` s `requiresOnDeviceRecognition`. Přepis se vloží pod přehrávač jako citace; volitelně ho AI v zařízení vyčistí (interpunkce, odstavce) a navrhne úkoly.
- Klik na větu v přepisu přeskočí na místo v nahrávce. Časové značky jsou v **synchronizovaném vedlejším souboru** `Hlasová poznámka-….m4a.transcript.json` vedle nahrávky v `attachments/` (původní přepis po segmentech s časy a jazykem). Index z něj jen čte (cache), takže značky přežijí přestavění indexu i synchronizaci na jiné zařízení.
- Text v poznámce se může lišit od původního přepisu (úprava rukou, vyčištění AI). Věty z poznámky se k segmentům přiřazují přibližnou shodou textu při indexaci; věta bez shody přeskočí na nejbližší předchozí přiřazený segment.
- Vedlejší soubor se přesouvá, přejmenovává a maže spolu s nahrávkou (05) a v zamčené poznámce se šifruje (16).
- **Neověřeno:** podpora češtiny pro přepis v zařízení. Pokud nebude, přepis bude jen pro podporované jazyky (případně volitelně přes API).
- Nahrávání pokračuje na pozadí (iOS background audio), při přerušení (hovor) se uloží, co se nahrálo.
