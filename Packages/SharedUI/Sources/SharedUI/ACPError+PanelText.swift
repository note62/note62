import AgentKit
import Foundation

extension ACPError {
    /// The text the panel shows. The package has no catalog, so what carries a size is written here: the size by the
    /// formatter in the language of the user, the sentence from the catalog of the app. The rest is the description.
    var panelText: String {
        switch self {
        case .lineTooLong(let limit):
            String(localized: "A message is longer than \(Int64(limit).formatted(.byteCount(style: .binary))).")
        case .imagesNotSupported:
            String(
                localized:
                    "This agent does not accept images. Remove the image, choose an agent that does, or describe it in words."
            )
        default:
            description
        }
    }
}
