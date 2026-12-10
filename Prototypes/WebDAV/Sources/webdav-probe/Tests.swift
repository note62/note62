import Foundation

typealias Row = (String, String)

func yn(_ b: Bool) -> String { b ? "ano" : "ne" }

func sleepSeconds(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

/// Popis ETagu: přítomnost a tvar (slabý, v uvozovkách).
func etagShape(_ e: String?) -> String {
    guard let e else { return "ne" }
    return (e.hasPrefix("W/") ? "slabý " : "") + (e.contains("\"") ? "v uvozovkách" : "bez uvozovek")
}

func code(_ r: Resp) -> String { "\(r.status)" }

struct Probe {
    let c: Client
    let dir: String   // testovací složka (bez lomítka na konci)

    // MARK: Server

    func options() async throws -> [Row] {
        let r = try await c.request("OPTIONS", dir + "/")
        let dav = r.headers["dav"] ?? "—"
        let allow = (r.headers["allow"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let need = ["PROPFIND", "MOVE", "MKCOL", "PUT", "DELETE"]
        let missing = need.filter { !allow.contains($0) }
        return [("OPTIONS: hlavička DAV", dav.count > 40 ? String(dav.prefix(40)) + "…" : dav),
                ("OPTIONS: chybí v Allow", missing.isEmpty ? "nic" : missing.joined(separator: " "))]
    }

    // MARK: MKCOL

    func mkcol() async throws -> [Row] {
        let noSlash = try await c.request("MKCOL", "\(dir)/mk1", exact: true)
        let slash = try await c.request("MKCOL", "\(dir)/mk2/", exact: true)
        let again = try await c.request("MKCOL", "\(dir)/mk2/", exact: true)
        let orphan = try await c.request("MKCOL", "\(dir)/mk-none/inner/", exact: true)
        return [
            ("MKCOL bez koncového „/“", code(noSlash)),
            ("MKCOL s koncovým „/“", code(slash)),
            ("MKCOL existující složky (očekáváno 405)", code(again)),
            ("MKCOL bez existujícího rodiče (očekáváno 409)", code(orphan)),
        ]
    }

    // MARK: ETag souborů

    func etagFile() async throws -> [Row] {
        let p = "\(dir)/etag.md"
        let r1 = try await c.put(p, "hello")
        let putEtag = r1.headers["etag"]
        let fresh = try await c.etag(p)
        let g = try await c.get(p)
        await sleepSeconds(1.2)
        let settled = try await c.etag(p)
        func strip(_ e: String?) -> String? { e.map { $0.hasPrefix("W/") ? String($0.dropFirst(2)) : $0 } }
        // 12 přepsání hned po sobě (stejná délka obsahu); sledujeme dvojice zápisů v téže sekundě
        _ = try await c.put(p, "r0".padding(toLength: 8, withPad: "x", startingAt: 0))
        var stamps: [Int] = [Int(Date().timeIntervalSince1970)]   // čas dokončení úvodního PUT
        var seen: [String?] = [try await c.etag(p)]
        for i in 1...12 {
            _ = try await c.put(p, "r\(i)".padding(toLength: 8, withPad: "x", startingAt: 0))
            stamps.append(Int(Date().timeIntervalSince1970))
            seen.append(try await c.etag(p))
        }
        let pairs = (0..<12).filter { stamps[$0 + 1] == stamps[$0] }  // dvojice s příznakem „stejná sekunda“
        let sameSecUnchanged = pairs.filter { seen[$0] == seen[$0 + 1] }.count
        let changes = zip(seen, seen.dropFirst()).filter { $0 != $1 }.count
        // totéž s odstupem 1,2 s
        var slow: [String?] = [seen.last!]
        for i in 1...3 {
            await sleepSeconds(1.2)
            _ = try await c.put(p, "slow-\(i)xx".padding(toLength: 8, withPad: "x", startingAt: 0))
            slow.append(try await c.etag(p))
        }
        let slowChanges = zip(slow, slow.dropFirst()).filter { $0 != $1 }.count
        return [
            ("PUT vrací kód", code(r1)),
            ("ETag souboru (PROPFIND)", etagShape(settled)),
            ("ETag čerstvě zapsaného souboru (< 1 s)", etagShape(fresh) + (strip(fresh) == strip(settled) ? "" : ", hodnota se po chvíli změnila")),
            ("ETag v odpovědi PUT", putEtag == nil ? "ne" : (strip(putEtag) == strip(settled) ? "ano, shodný s PROPFIND" : "ano, ale jiný než PROPFIND")),
            ("ETag v GET = PROPFIND", g.headers["etag"] == nil ? "GET bez ETagu" : yn(strip(g.headers["etag"]) == strip(fresh))),
            ("změna ETagu při 12 rychlých přepsáních (ze 12)", settled == nil ? "bez ETagu" : "\(changes)"),
            ("ETag stejný po zápisu v téže sekundě jako předchozí zápis", settled == nil ? "bez ETagu" : (pairs.isEmpty ? "nezměřeno" : "\(sameSecUnchanged) z \(pairs.count) dvojic")),
            ("změna ETagu při 3 přepsáních po 1,2 s (ze 3)", settled == nil ? "bez ETagu" : "\(slowChanges)"),
        ]
    }

    // MARK: ETag složek

    func etagFolder() async throws -> [Row] {
        // Všechny cesty složek mají koncové „/“ (Apache jinak vrací 301 a sonda by nic nezměřila).
        let root = dir + "/"
        let a = "\(dir)/A/", s = "\(dir)/A/S/"
        for d in [a, s] { _ = try await c.request("MKCOL", d) }
        _ = try await c.put("\(s)f.md", "v1")
        await sleepSeconds(1.2)
        typealias T = Client.Tag
        let before = (try await c.tag(s), try await c.tag(a), try await c.tag(root))
        _ = try await c.put("\(s)f.md", "v2-changed")
        let afterMod = (try await c.tag(s), try await c.tag(a), try await c.tag(root))
        await sleepSeconds(1.2)
        _ = try await c.put("\(s)new.md", "new")
        let afterNew = try await c.tag(s)
        await sleepSeconds(1.2)
        _ = try await c.request("DELETE", "\(s)new.md")
        let afterDel = try await c.tag(s)
        func changed(_ x: T, _ y: T) -> String {
            switch (x, y) {
            case (.error(let n), _), (_, .error(let n)): return "chyba \(n)"
            case (.absent, _), (_, .absent): return "bez ETagu"
            default: return yn(x != y)
            }
        }
        func shape(_ t: T) -> String {
            switch t {
            case .error(let n): return "chyba \(n)"
            case .absent: return "ne"
            case .value(let v): return etagShape(v) + (v.isEmpty ? " (PRÁZDNÝ)" : "")
            }
        }
        return [
            ("ETag složky (PROPFIND)", shape(before.0)),
            ("změna souboru → ETag přímé složky", changed(before.0, afterMod.0)),
            ("změna souboru → ETag nadřazené složky", changed(before.1, afterMod.1)),
            ("změna souboru → ETag kořene vaultu (2 úrovně výš)", changed(before.2, afterMod.2)),
            ("nový soubor → ETag složky", changed(afterMod.0, afterNew)),
            ("smazání souboru → ETag složky", changed(afterNew, afterDel)),
        ]
    }

    // MARK: PUT s podmínkami

    func putConditional() async throws -> [Row] {
        let p = "\(dir)/cond.md"
        _ = try await c.put(p, "base")
        await sleepSeconds(1.2)
        guard let e1 = try await c.etag(p) else {
            // Server ETag nevrací: ověříme aspoň, zda podmínky vůbec respektuje.
            let bogus = try await c.put(p, "bogus", headers: ["If-Match": "\"neexistuje\""])
            let afterBogus = try await c.get(p).text
            let missing = try await c.put("\(dir)/neexistuje.md", "x", headers: ["If-Match": "\"neexistuje\""])
            let missingExists = try await c.get("\(dir)/neexistuje.md").status == 200
            let n = "\(dir)/none.md"
            let new = try await c.put(n, "first", headers: ["If-None-Match": "*"])
            let again = try await c.put(n, "second", headers: ["If-None-Match": "*"])
            let nbody = try await c.get(n).text
            return [
                ("PUT If-Match (aktuální ETag) – očekáváno 2xx", "server ETag nevrací"),
                ("PUT If-Match (smyšlený ETag) – očekáváno 412", "\(bogus.status), obsah \(afterBogus == "base" ? "zachován" : "PŘEPSÁN")"),
                ("PUT If-Match na neexistující soubor – očekáváno 412", "\(missing.status)\(missingExists ? ", soubor VZNIKL" : "")"),
                ("PUT If-None-Match: * (nový soubor) – očekáváno 2xx", code(new)),
                ("PUT If-None-Match: * (existující) – očekáváno 412", "\(again.status), obsah \(nbody == "first" ? "zachován" : "PŘEPSÁN")"),
            ]
        }
        await sleepSeconds(1.2)
        _ = try await c.put(p, "second")
        await sleepSeconds(1.2)
        let e2 = try await c.etag(p)!
        // správný (aktuální, ustálený) ETag
        let ok = try await c.put(p, "third", headers: ["If-Match": e2])
        let afterOK = try await c.get(p).text
        // starý ETag
        let stale = try await c.put(p, "fourth-stale", headers: ["If-Match": e1])
        let afterStale = try await c.get(p).text
        let staleNote = e1 == e2 ? " (starý ETag byl shodný s aktuálním)" : ""
        // smyšlený ETag
        let bogus = try await c.put(p, "fifth-bogus", headers: ["If-Match": "\"neexistuje\""])
        let afterBogus = try await c.get(p).text
        // neexistující soubor
        let missing = try await c.put("\(dir)/neexistuje.md", "x", headers: ["If-Match": e1])
        let missingExists = try await c.get("\(dir)/neexistuje.md").status == 200
        // čerstvý ETag (< 1 s od zápisu)
        _ = try await c.put(p, "sixth")
        let freshTag = try await c.etag(p)!
        let freshPut = try await c.put(p, "seventh", headers: ["If-Match": freshTag])
        // If-None-Match: *
        let n = "\(dir)/none.md"
        let new = try await c.put(n, "first", headers: ["If-None-Match": "*"])
        let again = try await c.put(n, "second", headers: ["If-None-Match": "*"])
        let nbody = try await c.get(n).text
        func kept(_ b: String, _ want: String) -> String { b == want ? "obsah zachován" : "obsah PŘEPSÁN" }
        return [
            ("PUT If-Match (aktuální ETag) – očekáváno 2xx", "\(ok.status), \(afterOK == "third" ? "zapsáno" : "NEzapsáno")"),
            ("PUT If-Match (starý ETag) – očekáváno 412", "\(stale.status), \(kept(afterStale, afterOK))\(staleNote)"),
            ("PUT If-Match (smyšlený ETag) – očekáváno 412", "\(bogus.status), \(kept(afterBogus, afterStale))"),
            ("PUT If-Match na neexistující soubor – očekáváno 412", "\(missing.status)\(missingExists ? ", soubor VZNIKL" : "")"),
            ("PUT If-Match s čerstvým ETagem (< 1 s po zápisu)", "\(freshPut.status) (ETag \(etagShape(freshTag)))"),
            ("PUT If-None-Match: * (nový soubor) – očekáváno 2xx", code(new)),
            ("PUT If-None-Match: * (existující) – očekáváno 412", "\(again.status), \(kept(nbody, "first"))"),
        ]
    }

    // MARK: MOVE

    func move() async throws -> [Row] {
        let src = "\(dir)/mv-src.md", dst = "\(dir)/mv-dst.md", free = "\(dir)/mv-free.md"
        _ = try await c.put(src, "source")
        _ = try await c.put(dst, "target")
        let eSrc = try await c.etag(src)
        let dstURL = c.url(dst).absoluteString
        let clash = try await c.request("MOVE", src, headers: ["Destination": dstURL, "Overwrite": "F"])
        let dstBody = try await c.get(dst).text
        let srcStill = try await c.get(src).status == 200
        let freeURL = c.url(free).absoluteString
        let ok = try await c.request("MOVE", src, headers: ["Destination": freeURL, "Overwrite": "F"])
        let eMoved = try await c.etag(free)
        let gone = try await c.get(src).status
        // MOVE složky
        _ = try await c.request("MKCOL", "\(dir)/mvdir")
        _ = try await c.put("\(dir)/mvdir/x.md", "x")
        let dm = try await c.request("MOVE", "\(dir)/mvdir/", headers: ["Destination": c.url("\(dir)/mvdir2/").absoluteString, "Overwrite": "F"])
        let dmGet = try await c.get("\(dir)/mvdir2/x.md").status
        // totéž bez koncových lomítek
        _ = try await c.request("MKCOL", "\(dir)/mvdirB")
        _ = try await c.put("\(dir)/mvdirB/x.md", "x")
        let dm2 = try await c.request("MOVE", "\(dir)/mvdirB", headers: ["Destination": c.url("\(dir)/mvdirB2").absoluteString, "Overwrite": "F"])
        let dm2Get = try await c.get("\(dir)/mvdirB2/x.md").status
        return [
            ("MOVE na existující cíl s Overwrite: F – očekáváno 412", "\(clash.status), cíl \(dstBody == "target" ? "zachován" : "PŘEPSÁN"), zdroj \(srcStill ? "zůstal" : "zmizel")"),
            ("MOVE na volný cíl s Overwrite: F", "\(ok.status), zdroj \(gone == 404 ? "zmizel" : "zůstal")"),
            ("ETag souboru se po MOVE nezmění", eSrc == nil ? "bez ETagu" : yn(eSrc == eMoved)),
            ("MOVE složky (s koncovými „/“)", "\(dm.status), obsah \(dmGet == 200 ? "přesunut" : "NEpřesunut")"),
            ("MOVE složky (bez koncových „/“)", "\(dm2.status), obsah \(dm2Get == 200 ? "přesunut" : "NEpřesunut")"),
        ]
    }

    // MARK: PROPFIND

    func propfind() async throws -> [Row] {
        let t = "\(dir)/pf"
        for d in [t, "\(t)/sub", "\(t)/sub/deep"] { _ = try await c.request("MKCOL", d) }
        _ = try await c.put("\(t)/a.md", "a")
        _ = try await c.put("\(t)/sub/b.md", "b")
        _ = try await c.put("\(t)/sub/deep/c.md", "c")
        // očekávané počty: Depth 0 = 1, Depth 1 = 3 (složka, a.md, sub), infinity = 6
        func fmt(_ r: Resp, _ e: [Entry]) -> String { r.status == 207 ? "207, \(e.count) položek" : "\(r.status)" }
        let (r0, e0) = try await c.propfind(t + "/", depth: "0")
        let (r1, e1) = try await c.propfind(t + "/", depth: "1")
        let (ri, ei) = try await c.propfind(t + "/", depth: "infinity")
        let (rn, en) = try await c.propfind(t + "/", depth: nil)
        let (rs, es) = try await c.propfind(t, depth: "1")  // bez koncového lomítka
        return [
            ("PROPFIND Depth: 0 (očekáváno 1 položka)", fmt(r0, e0)),
            ("PROPFIND Depth: 1 (očekáváno 3 položky)", fmt(r1, e1)),
            ("PROPFIND Depth: infinity (očekáváno 6 položek)", fmt(ri, ei)),
            ("PROPFIND bez hlavičky Depth (RFC: infinity)", fmt(rn, en)),
            ("PROPFIND složky bez koncového „/“", rs.status == 207 ? "207, \(es.count) položek" : "\(rs.status)" + (rs.headers["location"] != nil ? " (přesměrování)" : "")),
            ("PROPFIND Depth: 1 vrací getcontentlength u souborů", yn(e1.filter { !$0.isCollection }.allSatisfy { $0.length != nil } && !e1.isEmpty)),
        ]
    }

    // MARK: getlastmodified

    func lastModified() async throws -> [Row] {
        let p = "\(dir)/mtime.md"
        let before = Date()
        _ = try await c.put(p, "t")
        let (_, e) = try await c.propfind(p, depth: "0")
        guard let lm = e.first?.lastModified else { return [("getlastmodified", "ne")] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let d = f.date(from: lm) else { return [("getlastmodified", "ano, ale nečitelný formát: \(lm)")] }
        let skew = d.timeIntervalSince(before)
        // dva zápisy v odstupu 1,5 s: liší se čas?
        await sleepSeconds(1.5)
        _ = try await c.put(p, "u")
        let (_, e2) = try await c.propfind(p, depth: "0")
        let d2 = e2.first?.lastModified.flatMap { f.date(from: $0) }
        let delta = d2.map { $0.timeIntervalSince(d) }
        return [
            ("getlastmodified (RFC 1123, sekundy)", "ano, \(lm)"),
            ("getlastmodified − čas klienta při PUT", String(format: "%+.1f s", skew)),
            ("getlastmodified roste mezi zápisy po 1,5 s", delta.map { $0 > 0 ? String(format: "ano, +%.0f s", $0) : String(format: "NE (rozdíl %+.0f s)", $0) } ?? "ne"),
        ]
    }

    // MARK: Cesty s diakritikou

    func unicode() async throws -> [Row] {
        let nfc = "Příliš žluťoučký kůň.md".precomposedStringWithCanonicalMapping
        let nfd = nfc.decomposedStringWithCanonicalMapping
        precondition(Array(nfc.unicodeScalars) != Array(nfd.unicodeScalars))
        let folder = "Složka s mezerou".precomposedStringWithCanonicalMapping
        let folderNFD = folder.decomposedStringWithCanonicalMapping
        let u = "\(dir)/uni"
        _ = try await c.request("MKCOL", u)
        let mk = try await c.request("MKCOL", "\(u)/\(folder)")
        let putNFC = try await c.put("\(u)/\(folder)/\(nfc)", "nfc-obsah")
        let getNFC = try await c.get("\(u)/\(folder)/\(nfc)")
        let getNFD = try await c.get("\(u)/\(folder)/\(nfd)")
        let getFolderNFD = try await c.get("\(u)/\(folderNFD)/\(nfc)")
        let (_, list) = try await c.propfind("\(u)/\(folder)/", depth: "1")
        let names = list.filter { !$0.isCollection }.map(\.name)
        func form(_ n: String) -> String {
            let sc = Array(n.unicodeScalars)
            if sc == Array(nfc.unicodeScalars) { return "NFC (beze změny)" }
            if sc == Array(nfd.unicodeScalars) { return "NFD (server převedl)" }
            return "jiný tvar: \(n)"
        }
        // druhý zápis pod NFD jménem: přepíše, nebo vznikne druhý soubor?
        let putNFD = try await c.put("\(u)/\(folder)/\(nfd)", "nfd-obsah")
        let (_, list2) = try await c.propfind("\(u)/\(folder)/", depth: "1")
        let count2 = list2.filter { !$0.isCollection }.count
        let nfcAfter = try await c.get("\(u)/\(folder)/\(nfc)").text
        // zvláštní znaky
        let odd = "a+b #1 %20 &x ?.md"
        let putOdd = try await c.put("\(u)/\(odd)", "odd")
        let getOdd = try await c.get("\(u)/\(odd)")
        let (_, l3) = try await c.propfind("\(u)/", depth: "1")
        let oddName = l3.first(where: { !$0.isCollection && $0.name.hasPrefix("a+b") })?.name
        return [
            ("MKCOL složky s mezerou a diakritikou", code(mk)),
            ("PUT + GET (NFC cesta)", "\(putNFC.status) / \(getNFC.status)"),
            ("GET stejného souboru pod NFD jménem", getNFD.status == 200 ? "200 (server ztotožňuje NFC=NFD)" : "\(getNFD.status) (NFC a NFD jsou různé soubory)"),
            ("GET přes NFD jméno složky", getFolderNFD.status == 200 ? "200 (ztotožňuje)" : "\(getFolderNFD.status)"),
            ("PROPFIND vrací jméno v tvaru", names.first.map(form) ?? "—"),
            ("PUT pod NFD jménem: počet souborů ve složce", "\(putNFD.status), souborů: \(count2)" + (count2 == 1 ? ", NFC obsah \(nfcAfter == "nfd-obsah" ? "přepsán" : "zachován")" : "")),
            ("PUT/GET jména s „+ # % & ?“ a mezerami", "\(putOdd.status) / \(getOdd.status)" + (oddName.map { $0 == odd ? ", jméno shodné" : ", jméno JINÉ: \($0)" } ?? ", ve výpisu chybí")),
        ]
    }

    // MARK: Velký soubor

    func large(file: URL, size: Int) async throws -> [Row] {
        let p = "\(dir)/velky-50mb.bin"
        let t0 = Date()
        let r = try await c.request("PUT", p, file: file)
        let tPut = Date().timeIntervalSince(t0)
        guard (200..<300).contains(r.status) else { return [("PUT 50 MB", "selhalo: \(r.status)")] }
        let (_, e) = try await c.propfind(p, depth: "0")
        let t1 = Date()
        let g = try await c.get(p)
        let tGet = Date().timeIntervalSince(t1)
        let orig = try Data(contentsOf: file, options: .mappedIfSafe)
        let same = g.body.count == size && orig == g.body
        // podmíněná výměna velkého souboru s If-Match
        return [
            ("PUT 50 MB", String(format: "%d, %.1f s", r.status, tPut)),
            ("GET 50 MB: shodný obsah", String(format: "%@, %.1f s", yn(same), tGet)),
            ("PROPFIND getcontentlength = 50 MB", yn(e.first?.length == size)),
        ]
    }
}
