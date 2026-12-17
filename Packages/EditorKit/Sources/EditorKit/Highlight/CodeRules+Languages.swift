import Foundation

/// The rules of the languages added after the first set (docs/03): the C family, SQL, HTML and CSS.
extension CodeRules {
    private static let cOperators = units("=+-*/%<>!&|^~?")

    /// A language of the C family: `//` and `/* */` comments, strings in quotes (`"""` blocks where the
    /// language has them), and numbers with suffixes (`10u`, `1.5f`, `5u32`).
    private static func cFamily(
        _ keywords: String, quotes: String = "\"'", triple: Bool = false, marks: String = "",
        multiline: String = ""
    ) -> CodeRules {
        CodeRules(
            keywords: words(keywords), quotes: units(quotes), multilineQuotes: units(multiline), tripleQuotes: triple,
            noEscapeQuotes: [], slashComment: true, blockComment: true, hashComment: false,
            operators: cOperators, numberSuffix: true, attributeMarks: units(marks))
    }

    static let swift = cFamily(
        """
        associatedtype class deinit enum extension fileprivate func import init inout internal let open \
        operator private precedencegroup protocol public rethrows static struct subscript typealias var break \
        case catch continue default defer do else fallthrough for guard if in repeat return throw switch where \
        while Any as await async false is nil self Self super throws true try some any actor nonisolated \
        mutating nonmutating lazy final override required convenience weak unowned indirect
        """, quotes: "\"", triple: true, marks: "@#")

    static let go = CodeRules(
        keywords: words(
            """
            break case chan const continue default defer else fallthrough for func go goto if import interface \
            map package range return select struct switch type var true false nil iota
            """),
        quotes: units("\"'`"), multilineQuotes: units("`"), tripleQuotes: false, noEscapeQuotes: units("`"),
        slashComment: true, blockComment: true, hashComment: false, operators: cOperators, numberSuffix: true)

    static let rust = cFamily(
        """
        as async await break const continue crate dyn else enum extern false fn for if impl in let loop match \
        mod move mut pub ref return self Self static struct super trait true type unsafe use where while union
        """, multiline: "\"")

    static let java = cFamily(
        """
        abstract assert boolean break byte case catch char class const continue default do double else enum \
        extends final finally float for goto if implements import instanceof int interface long native new \
        package private protected public return short static strictfp super switch synchronized this throw \
        throws transient try void volatile while true false null var record yield sealed permits
        """, triple: true, marks: "@")

    static let kotlin = cFamily(
        """
        as break class continue do else false for fun if in interface is null object package return super this \
        throw true try typealias typeof val var when while by catch constructor finally import init abstract \
        annotation companion const crossinline data enum external final infix inline inner internal lateinit \
        noinline open operator out override private protected public reified sealed suspend tailrec vararg
        """, triple: true, marks: "@")

    static let clang = cFamily(
        """
        auto break case char const continue default do double else enum extern float for goto if inline int \
        long register restrict return short signed sizeof static struct switch typedef union unsigned void \
        volatile while bool true false NULL nullptr class namespace template typename public private protected \
        virtual override final new delete this using try catch throw operator constexpr noexcept static_cast \
        dynamic_cast reinterpret_cast const_cast explicit friend mutable decltype
        """, marks: "#")

    static let sql = CodeRules(
        keywords: words(
            """
            select from where and or not null insert into values update set delete create table drop alter add \
            column index view primary key foreign references unique default check constraint join inner left \
            right outer full cross on as group by order having limit offset union all distinct case when then \
            else end in is like between exists asc desc with begin commit rollback transaction true false count \
            sum avg min max cast if replace returning using natural over partition truncate grant revoke \
            database schema
            """),
        quotes: units("\"'`"), multilineQuotes: units("'\"`"), tripleQuotes: false, noEscapeQuotes: units("'\"`"),
        slashComment: false, blockComment: true, hashComment: false, operators: units("=<>+-*/%|"),
        caseInsensitive: true, dashComment: true)

    static let html = CodeRules(
        keywords: [], quotes: units("\"'"), multilineQuotes: units("\"'"), tripleQuotes: false,
        noEscapeQuotes: units("\"'"), slashComment: false, blockComment: false, hashComment: false,
        operators: [], hyphenIdent: true)

    static let css = CodeRules(
        keywords: words("important inherit initial unset"),
        quotes: units("\"'"), multilineQuotes: [], tripleQuotes: false, noEscapeQuotes: [],
        slashComment: false, blockComment: true, hashComment: false, operators: [],
        hyphenIdent: true, numberSuffix: true, attributeMarks: units("@#"))
}
