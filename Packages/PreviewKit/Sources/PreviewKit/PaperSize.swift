import Foundation

/// The paper of the region (iOS has no default paper of a printer to ask, docs/04): Letter where Letter is the
/// standard (CLDR), else A4. In points.
public enum PaperSize {
    static let letter = CGSize(width: 612, height: 792)
    static let a4 = CGSize(width: 595.28, height: 841.89)

    private static let letterRegions: Set<String> = [
        "US", "CA", "MX", "PH", "CL", "CO", "CR", "GT", "NI", "PA", "SV", "VE", "BZ", "PR",
    ]

    public static func points(forRegion region: String?) -> CGSize {
        region.map { letterRegions.contains($0.uppercased()) } == true ? letter : a4
    }
}
