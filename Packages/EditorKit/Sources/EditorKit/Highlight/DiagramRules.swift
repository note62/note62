import Foundation

/// The words each diagram language highlights, lowercased (the languages do not tell the case apart in these
/// places, and `Note` is as common as `note`).
struct DiagramRules {
    /// Keywords when they are the first word of a line.
    let lineStart: Set<String>
    /// Keywords wherever they stand.
    let anywhere: Set<String>
    /// First words after which a `:` starts the text of the statement (`note over A: text`).
    let colonText: Set<String>

    static func rules(for language: DiagramLanguage) -> DiagramRules {
        switch language {
        case .mermaid: mermaid
        case .plantuml: plantuml
        case .graphviz: graphviz
        }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    static let mermaid = DiagramRules(
        lineStart: words(
            """
            flowchart graph sequencediagram classdiagram statediagram statediagram-v2 erdiagram journey gantt pie \
            gitgraph mindmap timeline quadrantchart requirementdiagram c4context c4container c4component c4dynamic \
            c4deployment sankey-beta xychart-beta block-beta architecture-beta packet-beta kanban subgraph end \
            direction participant actor activate deactivate note loop alt else opt par and rect critical option \
            break autonumber title section dateformat axisformat tickinterval excludes includes todaymarker \
            acctitle accdescr class classdef state style linkstyle click link callback commit branch checkout merge \
            cherry-pick namespace interface box create destroy
            """),
        anywhere: words("as of over left right"),
        colonText: words("note title acctitle accdescr"))

    static let plantuml = DiagramRules(
        lineStart: words(
            """
            participant actor boundary control entity database collections queue class interface abstract enum \
            annotation package namespace node folder frame cloud rectangle component usecase state object map json \
            yaml note rnote hnote end endnote legend endlegend title header footer caption skinparam hide show alt \
            else opt loop par break critical group activate deactivate destroy create return autonumber start stop \
            if elseif endif while endwhile repeat fork endfork partition split detach kill skin scale newpage ref box \
            endbox left right top bottom together mainframe label artifact card hexagon person stack storage agent \
            circle diamond
            """),
        anywhere: words("as of over extends implements then left right top bottom direction"),
        colonText: words("note rnote hnote title header footer caption"))

    static let graphviz = DiagramRules(
        lineStart: [], anywhere: words("graph digraph subgraph node edge strict"), colonText: [])

    /// The directions that follow `flowchart` / `graph` / `direction` in Mermaid.
    static let mermaidDirections = words("td tb bt rl lr")
    static let mermaidDirectionHeads = words("flowchart graph direction")
}
