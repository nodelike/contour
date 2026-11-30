import XCTest
import EQCoreC
import EQAppCore

final class SmokeTests: XCTestCase {
    func testDefaultParams() {
        let s15 = eq_params_default_s15_ap6()
        XCTAssertEqual(s15.gains_db.0, 12.7, accuracy: 0.01)
        XCTAssertEqual(s15.gains_db.1, 13.4, accuracy: 0.01)
        XCTAssertEqual(EQAppCoreInfo.bandCount, 10)
    }
}
