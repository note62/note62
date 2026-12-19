import Foundation
import Testing
import VaultKit

@testable import IndexKit

#if canImport(NaturalLanguage)
/// Notes on distinct topics and queries that say the same in other words (docs/17, "Sémantické hledání").
private let qualityNotes: [(title: String, text: String)] = [
    (
        "Servis kola",
        "Na jaře je potřeba promazat řetěz, seřídit přehazovačku a zkontrolovat brzdové destičky. "
            + "Pláště jsem nahustil na tři atmosféry a vyměnil prasklou duši."
    ),
    (
        "Rajčata na balkoně",
        "Sazenice rajčat jsem přesadil do větších květináčů. "
            + "Zalévám je každý večer, hnojím kopřivovým výluhem a vyštipuji zálistky, aby rostly plody."
    ),
    (
        "Hypotéka",
        "Banka nabízí fixaci úroku na pět let. "
            + "Porovnal jsem měsíční splátku, poplatky za vedení úvěru a možnost mimořádné splátky bez sankce."
    ),
    (
        "Daňové přiznání",
        "Do konce března podat přiznání k dani z příjmů. "
            + "Potřebuji potvrzení od zaměstnavatele, doklad o úrocích z hypotéky a potvrzení o daru."
    ),
    (
        "Očkování psa",
        "Veterinář připomněl přeočkování proti vzteklině. "
            + "Pes dostal i odčervení a čip je zapsaný v registru."
    ),
    (
        "Dovolená v Chorvatsku",
        "Apartmán u moře v Makarské máme zamluvený na srpen. "
            + "Trajekt na ostrov Brač jezdí každé dvě hodiny, vezmeme šnorchl a ploutve."
    ),
    (
        "Záloha serveru",
        "Každou noc se databáze zálohuje na externí disk a jednou týdně do cloudu. "
            + "Obnovu ze zálohy jsem naposledy zkoušel v říjnu."
    ),
    (
        "Recept na svíčkovou",
        "Hovězí zadní marinovat přes noc se zeleninou, pak péct a omáčku rozmixovat se smetanou. "
            + "Podávat s houskovým knedlíkem a brusinkami."
    ),
    (
        "Výměna pneumatik",
        "Na zimní gumy přezout do konce října. "
            + "Pneuservis má volný termín ve čtvrtek, letní kola uložím v garáži."
    ),
    (
        "Schůzka s klientem",
        "Klient chce upravit nabídku, snížit cenu o deset procent a posunout termín dodání. "
            + "Smlouvu pošle právník do pátku."
    ),
    (
        "Nákupní seznam",
        "Mléko, chléb, máslo, vajíčka, jablka, těstoviny a prací prášek. "
            + "Nezapomenout na krmení pro kočku."
    ),
    (
        "Běžecký trénink",
        "Tento týden tři výběhy: intervaly na dráze, dlouhý klidný běh dvanáct kilometrů a lehké vyklusání. "
            + "Cílem je půlmaraton pod dvě hodiny."
    ),
    (
        "Wi-Fi doma",
        "Router v obýváku nepokrývá ložnici. "
            + "Koupím mesh systém se dvěma jednotkami a nastavím oddělenou síť pro hosty."
    ),
    (
        "Narozeniny babičky",
        "Babička slaví osmdesátiny v sobotu. "
            + "Objednat dort, koupit kytici a připravit fotoalbum se starými snímky z rodiny."
    ),
    (
        "Lékař a krevní testy",
        "Praktická lékařka poslala na odběr krve kvůli cholesterolu. "
            + "Výsledky budou za týden, pak kontrola tlaku."
    ),
    (
        "Stěhování",
        "Krabice zabalit podle místností, objednat stěhovací firmu na patnáctého a přehlásit trvalé bydliště na úřadě."
    ),
    (
        "Učení španělštiny",
        "Každý den patnáct minut slovíček v aplikaci a jednou týdně konverzace s lektorkou. "
            + "Opakuji nepravidelná slovesa v minulém čase."
    ),
    (
        "Elektřina a energie",
        "Dodavatel zvyšuje cenu za kilowatthodinu. "
            + "Zvažuji fotovoltaiku na střechu a tepelné čerpadlo místo plynového kotle."
    ),
    (
        "Kniha o historii",
        "Čtu knihu o třicetileté válce, o defenestraci a bitvě na Bílé hoře. "
            + "Zajímavé jsou kapitoly o Valdštejnovi."
    ),
    (
        "Oprava pračky",
        "Pračka přestala odčerpávat vodu. "
            + "Technik vyčistil filtr a vyměnil čerpadlo, záruka na opravu je půl roku."
    ),
    (
        "Firemní rozpočet",
        "Na příští rok plánujeme rozpočet oddělení: mzdy, licence softwaru, školení a cestovné. "
            + "Finanční ředitel chce úsporu pět procent."
    ),
    (
        "Pečení chleba",
        "Kvásek krmím moukou a vodou každý den. "
            + "Těsto nechám kynout přes noc v lednici a ráno peču v litinovém hrnci."
    ),
    (
        "Hory v zimě",
        "Na lyže do Krkonoš v únoru, chata pod Sněžkou. "
            + "Zkontrolovat vázání, vosk na běžky a lavinovou předpověď."
    ),
    (
        "Heslo a bezpečnost",
        "Zapnout dvoufázové ověření u e-mailu a banky, hesla uložit do správce hesel a staré účty zrušit."
    ),
]

private let qualityQueries: [(query: String, expected: String)] = [
    ("jak namazat řetěz na bicyklu", "Servis kola"), ("pěstování zeleniny v květináči", "Rajčata na balkoně"),
    ("splácení úvěru na byt", "Hypotéka"), ("termín pro finanční úřad", "Daňové přiznání"),
    ("návštěva zvěrolékaře s pejskem", "Očkování psa"), ("letní prázdniny u Jadranu", "Dovolená v Chorvatsku"),
    ("zálohování dat a obnova", "Záloha serveru"), ("tradiční české jídlo s omáčkou", "Recept na svíčkovou"),
    ("přezouvání auta na zimu", "Výměna pneumatik"), ("jednání o zakázce a slevě", "Schůzka s klientem"),
    ("co koupit v obchodě", "Nákupní seznam"), ("příprava na závod v běhu", "Běžecký trénink"),
    ("slabý signál internetu v bytě", "Wi-Fi doma"), ("oslava kulatého výročí v rodině", "Narozeniny babičky"),
    ("výsledky vyšetření u doktora", "Lékař a krevní testy"), ("přestěhování do nového bytu", "Stěhování"),
    ("jak se naučit cizí jazyk", "Učení španělštiny"), ("solární panely a úspora za energie", "Elektřina a energie"),
    ("české dějiny sedmnáctého století", "Kniha o historii"), ("porouchaný domácí spotřebič", "Oprava pračky"),
    ("plánování nákladů firmy", "Firemní rozpočet"), ("domácí kváskové pečivo", "Pečení chleba"),
    ("lyžování na horách", "Hory v zimě"), ("ochrana účtů na internetu", "Heslo a bezpečnost"),
]

/// The search by meaning with the model of the system finds the note a query means (a runner without the model
/// skips it). The score is the mean reciprocal rank of the expected note; docs/17 has the measured values.
@Suite(.serialized, .enabled(if: systemTestsEnabled && SystemTextEmbedder() != nil), .timeLimit(.minutes(5)))
struct SemanticQualityTests {
    @Test func queriesFindTheNotesTheyMean() async throws {
        let embedder = try #require(SystemTextEmbedder())
        let env = try TestVault()
        for note in qualityNotes { try env.write("\(note.title).md", "# \(note.title)\n\n\(note.text)\n") }
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        try await IndexEnricher(vault: env.vault, index: index, embedder: embedder, extractor: nil).run()
        #expect(try await index.embeddingStatus().isComplete)
        var reciprocalRanks = 0.0
        var first = 0
        for (query, expected) in qualityQueries {
            let hits = try await index.semanticSearch(query, embedder: embedder, limit: qualityNotes.count)
            let rank = (hits.firstIndex { $0.note.path == "\(expected).md" } ?? qualityNotes.count) + 1
            reciprocalRanks += 1 / Double(rank)
            if rank == 1 { first += 1 }
        }
        let score = reciprocalRanks / Double(qualityQueries.count)
        print("semantic quality: MRR \(String(format: "%.3f", score)), first \(first) of \(qualityQueries.count)")
        #expect(score >= 0.6)
    }

    /// Texts in one call get about the vectors they get alone; a long text and one without words are handled.
    @Test func textsTogetherGetTheVectorsTheyGetAlone() throws {
        let embedder = try #require(SystemTextEmbedder())
        let notes = qualityNotes.prefix(6).map { "\($0.title)\n\($0.text)" }
        let texts = notes + ["…", String(repeating: "Dlouhý text o kole. ", count: 60)]
        let together = try embedder.embed(batch: texts)
        #expect(together[6] == nil)
        for (position, text) in texts.enumerated() where position != 6 {
            let alone = try embedder.embed(text)
            let vector = try #require(together[position])
            #expect(zip(alone, vector).reduce(0) { $0 + $1.0 * $1.1 } > 0.9)
        }
        #expect(embedder.modelID.hasSuffix(".packed"))  // the vectors of the earlier way are made again
    }

    /// A vault of 4 000 notes (12 000 chunks) is done in well under a minute (docs/17, "Rychlost"; before #870 it took
    /// minutes).
    @Test func aGeneratedVaultIsEmbeddedInTime() async throws {
        let embedder = try #require(SystemTextEmbedder())
        let env = try TestVault()
        for number in 0..<4_000 {
            let note = qualityNotes[number % qualityNotes.count]
            let sections = (1...3).map { "## Část \($0)\n\n\(note.text) Poznámka \(number)." }
            try env.write("\(note.title) \(number).md", "# \(note.title)\n\n" + sections.joined(separator: "\n\n"))
        }
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let started = Date()
        let report = try await IndexEnricher(vault: env.vault, index: index, embedder: embedder, extractor: nil).run()
        let seconds = Date().timeIntervalSince(started)
        print("system model: \(report.embeddedChunks) chunks in \(String(format: "%.1f", seconds)) s")
        #expect(try await index.embeddingStatus().isComplete)
        #expect(seconds < 45)  // measured 22 to 26 s (release, index-bench), the tests run as debug
    }
}
#endif
