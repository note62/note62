import Testing

@testable import Note62dKit

struct TOMLTests {
    @Test func parsesScalarsTablesAndArrays() throws {
        let document = try TOML.parse(
            """
            top = "x"          # a comment
            literal = 'C:\\path'
            number = 1_000
            flag = true

            [a.b]
            list = ["one", 'two', "with # hash"]
            multi = [
              "p",   # first
              "q",
            ]
            empty = []

            [[items]]
            name = "first"
            [[items]]
            name = "second"
            [items.extra]
            """)
        #expect(document["top"] == .string("x"))
        #expect(document["literal"] == .string("C:\\path"))
        #expect(document["number"] == .integer(1000))
        #expect(document["flag"] == .bool(true))
        let b = document["a"]?.tableValue?["b"]?.tableValue
        #expect(b?["list"] == .array([.string("one"), .string("two"), .string("with # hash")]))
        #expect(b?["multi"] == .array([.string("p"), .string("q")]))
        #expect(b?["empty"] == .array([]))
        let items = document["items"]?.arrayValue
        #expect(items?.count == 2)
        #expect(items?[0].tableValue?["name"] == .string("first"))
        #expect(items?[1].tableValue?["name"] == .string("second"))
        #expect(items?[1].tableValue?["extra"] == .table([:]))
    }

    @Test func parsesEscapes() throws {
        let document = try TOML.parse(#"s = "a\tb\n\"q\" \\ \u00e1 \U0001F600""#)
        #expect(document["s"] == .string("a\tb\n\"q\" \\ á 😀"))
    }

    @Test func acceptsWindowsLineEnds() throws {
        let document = try TOML.parse("a = 1\r\n[t]\r\nb = \"x\"\r\n")
        #expect(document["a"] == .integer(1))
        #expect(document["t"]?.tableValue?["b"] == .string("x"))
    }

    @Test func quotedKeys() throws {
        let document = try TOML.parse("[\"a b\"]\n\"k.k\" = 1\n")
        #expect(document["a b"]?.tableValue?["k.k"] == .integer(1))
    }

    @Test func reportsErrorsWithTheirLine() {
        func line(_ text: String) -> Int? {
            do {
                _ = try TOML.parse(text)
                return nil
            } catch let error as TOMLError {
                return error.line
            } catch {
                return -1
            }
        }
        #expect(line("a = 1\nb\n") == 2)
        #expect(line("a = 1\na = 2\n") == 2)
        #expect(line("a = \"open\n") == 1)
        #expect(line("\n\na = bogus\n") == 3)
        #expect(line("a = 1.5\n") == 1)
        #expect(line("a = { b = 1 }\n") == 1)
        #expect(line("a.b = 1\n") == 1)
        #expect(line("a = [1, 2\n") == 1)
        #expect(line("a = 1\n[a]\n") == 2)
        #expect(line("[t]\n[[t]]\n") == 2)
        #expect(line("a = \"\\q\"\n") == 1)
        #expect(line("a = 1 2\n") == 1)
    }
}
