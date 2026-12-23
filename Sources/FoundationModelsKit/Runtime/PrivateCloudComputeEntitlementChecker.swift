import Foundation

#if os(macOS)
import Security
#endif

public struct PrivateCloudComputeEntitlementChecker: Sendable {
    public static let entitlement = "com.apple.developer.private-cloud-compute"

    public init() {}

    /// Reads this process's code signature on macOS.
    ///
    /// Other platforms have no public API for reading an app's own entitlements, so the result there
    /// is always `.unknown`, for entitled and unentitled apps alike. Only a request settles it.
    public func authorization() -> FoundationModelRuntimeAuthorization {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else {
            return .unknown
        }
        let value = SecTaskCopyValueForEntitlement(
            task,
            Self.entitlement as CFString,
            nil
        )
        return (value as? Bool) == true ? .granted : .missing
        #else
        return .unknown
        #endif
    }
}
