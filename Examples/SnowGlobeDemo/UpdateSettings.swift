// Whether this copy of the app looks for updates of itself.

import Foundation

enum UpdateSettings {
    /// True when the app's Info.plist names a build number, the address of
    /// the list of updates and the public key that every update is checked
    /// against, each as a string that is not empty.
    ///
    /// Only then does the app make its updater. A copy built without them
    /// (a plain build of the project, without a version or a key) has no
    /// updater, no Check for Updates… line and makes no request: the updater
    /// cannot start for an app without a build number and would say so in an
    /// alert at every launch, and without a key no update could be trusted.
    static func takesUpdates(info: [String: Any]?) -> Bool {
        ["CFBundleVersion", "SUFeedURL", "SUPublicEDKey"].allSatisfy { key in
            guard let value = info?[key] as? String else { return false }
            return !value.isEmpty
        }
    }
}
