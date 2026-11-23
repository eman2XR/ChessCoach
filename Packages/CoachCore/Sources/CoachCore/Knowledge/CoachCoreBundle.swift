import Foundation

/// The bundle holding CoachCore's resources, whether it is built as a Swift package or as a framework.
enum CoachCoreBundle {
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        Bundle.module
        #else
        Bundle(for: BundleToken.self)
        #endif
    }
}

private final class BundleToken {}
