import AgentKit
import SharedUI
import SwiftUI

/// The names of the providers as the settings and the panel show them: the brand, and the localized "local" label
/// for what runs on this machine (`ProviderKind.isLocal`).
enum ProviderTitle {
    static func text(_ choice: ProviderChoice) -> String {
        if choice == .appleOnDevice { return String(localized: "Apple (on this device)") }
        if choice.isLocal { return String(localized: "\(choice.displayName) · local") }
        return choice.displayName
    }
}
