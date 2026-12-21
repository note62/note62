import AgentKit
import SharedUI
import SwiftUI

/// The names of the providers as the panel offers them: "<Name> (API)" (#1040, `ProviderChoice.panelTitle`).
enum ProviderTitle {
    static func text(_ choice: ProviderChoice) -> String { choice.panelTitle }
}
