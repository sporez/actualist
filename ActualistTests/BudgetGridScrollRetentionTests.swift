import Foundation
import Testing
@testable import Actualist

struct BudgetGridScrollRetentionTests {
    private typealias Sample = BudgetGridScrollRetention.Sample

    @Test func returnsToTheHeldPositionOnceTheGridCanReachItAgain() {
        var retention = BudgetGridScrollRetention()
        // Details open during a rubber-band overscroll.
        #expect(retention.update(Sample(position: 51, maximum: 44), showsDetails: false) == nil)
        // One month's shorter header lets every row fit.
        #expect(retention.update(Sample(position: 0, maximum: 0), showsDetails: true) == nil)
        #expect(retention.update(Sample(position: 0, maximum: 0), showsDetails: false) == nil)
        #expect(retention.update(Sample(position: 0, maximum: 44), showsDetails: false) == 44)
        #expect(retention.update(Sample(position: 0, maximum: 44), showsDetails: false) == nil)
    }

    @Test(arguments: [true, false])
    func releasingForgetsTheHeldPosition(whileDetailsAreShown: Bool) {
        var retention = BudgetGridScrollRetention()
        _ = retention.update(Sample(position: 44, maximum: 44), showsDetails: false)
        _ = retention.update(Sample(position: 0, maximum: 0), showsDetails: true)
        if !whileDetailsAreShown { _ = retention.update(Sample(position: 0, maximum: 0), showsDetails: false) }
        retention.release()
        if whileDetailsAreShown { _ = retention.update(Sample(position: 0, maximum: 0), showsDetails: true) }
        #expect(retention.update(Sample(position: 0, maximum: 44), showsDetails: false) == nil)
    }
}
