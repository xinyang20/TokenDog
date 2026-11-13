import Foundation

public enum CoreLanguage {
    public static var bundle: Bundle { .module }

    /// Labels read from an older ledger retain their original identity until presentation.
    public static func display(_ source: String) -> String {
        Bundle.module.localizedString(forKey: source, value: source, table: nil)
    }
}
