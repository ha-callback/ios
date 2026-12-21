import Testing
@testable import Callback
#if canImport(UIKit)
import UIKit
#endif

/// The first screen shows the integration's blue house.
struct BrandIconTests {
    #if canImport(UIKit)
    @Test func theBlueHouseIsInTheApp() {
        #expect(UIImage(named: "BrandIcon") != nil)
    }
    #endif
}
