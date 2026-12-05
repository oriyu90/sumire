import XCTest
@testable import sumire

final class SumireTests: XCTestCase {
    func testProductIdentity() {
        XCTAssertEqual(ProductIdentity.displayName, "sumire")
        XCTAssertEqual(ProductIdentity.bundleID, "app.oriyu90.sumire")
        XCTAssertEqual(ProductIdentity.bundleIDDev, "app.oriyu90.sumire.dev")
    }
}
