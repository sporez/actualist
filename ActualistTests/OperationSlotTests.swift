import Foundation
import Testing
@testable import Actualist

struct OperationSlotTests {
    @Test func beginCancelsThePreviousTaskAndMarksItStale() async {
        var slot = OperationSlot()
        let first = slot.begin()
        let started = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        slot.task = started

        let second = slot.begin()

        #expect(started.isCancelled)
        #expect(!slot.isCurrent(first))
        #expect(slot.isCurrent(second))
    }

    @Test func finishDropsTheTaskOnlyForTheCurrentRequest() {
        var slot = OperationSlot()
        let stale = slot.begin()
        let current = slot.begin()
        slot.task = Task {}

        slot.finish(stale)
        #expect(slot.task != nil)
        slot.finish(current)
        #expect(slot.task == nil)
    }

    @Test func cancelReturnsTheCancelledTaskAndInvalidatesTheRequest() {
        var slot = OperationSlot()
        let request = slot.begin()
        let task = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        slot.task = task

        let cancelled = slot.cancel()

        #expect(cancelled == task)
        #expect(task.isCancelled)
        #expect(slot.task == nil)
        #expect(!slot.isCurrent(request))
    }
}
