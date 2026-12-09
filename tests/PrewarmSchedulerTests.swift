import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("PrewarmScheduler")
struct PrewarmSchedulerTests {
    @Test("Schedules work serially with max 1 concurrent job and coalesces duplicate keys")
    func serialExecutionAndCoalescing() throws {
        final class Tracker: @unchecked Sendable {
            let lock = NSLock()
            var active = 0
            var maxObservedActive = 0
            var startedKeys: [String] = []
            let firstStarted = DispatchSemaphore(value: 0)
            let releaseFirst = DispatchSemaphore(value: 0)
            let allDone = DispatchSemaphore(value: 0)
            var completed = 0
        }
        let tracker = Tracker()

        let scheduler = PrewarmScheduler(isEnabledProvider: { true }) { path, _, token in
            guard !token.isCancelled else { return }
            tracker.lock.lock()
            tracker.active += 1
            tracker.maxObservedActive = max(tracker.maxObservedActive, tracker.active)
            tracker.startedKeys.append(path)
            let isFirst = tracker.startedKeys.count == 1
            tracker.lock.unlock()

            if isFirst {
                tracker.firstStarted.signal()
                _ = tracker.releaseFirst.wait(timeout: .now() + 5)
            }

            tracker.lock.lock()
            tracker.active -= 1
            tracker.completed += 1
            let doneCount = tracker.completed
            tracker.lock.unlock()

            if doneCount == 2 {
                tracker.allDone.signal()
            }
        }

        // Schedule k1 twice (coalesced) and k2 twice (coalesced while k1 is running)
        #expect(scheduler.schedule(key: "k1", path: "/a.braw", maxWidth: 1280) == true)
        #expect(scheduler.schedule(key: "k1", path: "/a.braw", maxWidth: 1280) == false)

        #expect(tracker.firstStarted.wait(timeout: .now() + 3) == .success)

        #expect(scheduler.schedule(key: "k2", path: "/b.braw", maxWidth: 1280) == true)
        #expect(scheduler.schedule(key: "k2", path: "/b.braw", maxWidth: 1280) == false)

        tracker.releaseFirst.signal()
        #expect(tracker.allDone.wait(timeout: .now() + 3) == .success)

        #expect(tracker.maxObservedActive == 1)
        #expect(tracker.startedKeys == ["/a.braw", "/b.braw"])
    }

    @Test("Does not schedule when disabled and cancels active/queued jobs when preference is turned off")
    func respectsDisabledAndCancelsOnToggleOff() throws {
        final class State: @unchecked Sendable {
            let lock = NSLock()
            var enabled = false
            var cancelledObserved = false
            var startedPaths: [String] = []
            let firstStarted = DispatchSemaphore(value: 0)
            let firstExited = DispatchSemaphore(value: 0)
        }
        let state = State()

        let scheduler = PrewarmScheduler(isEnabledProvider: {
            state.lock.lock()
            defer { state.lock.unlock() }
            return state.enabled
        }) { path, _, token in
            state.lock.lock()
            state.startedPaths.append(path)
            state.lock.unlock()

            state.firstStarted.signal()
            let deadline = Date().addingTimeInterval(3)
            while !token.isCancelled && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            state.lock.lock()
            state.cancelledObserved = token.isCancelled
            state.lock.unlock()
            state.firstExited.signal()
        }

        // Disabled -> rejected immediately
        #expect(scheduler.schedule(key: "k0", path: "/off.braw", maxWidth: 1280) == false)

        // Enable, start k1, queue k2, then disable -> k1 token is cancelled and k2 never runs
        state.lock.lock()
        state.enabled = true
        state.lock.unlock()
        scheduler.setEnabled(true)

        #expect(scheduler.schedule(key: "k1", path: "/first.braw", maxWidth: 1280) == true)
        #expect(state.firstStarted.wait(timeout: .now() + 3) == .success)
        #expect(scheduler.schedule(key: "k2", path: "/second.braw", maxWidth: 1280) == true)

        state.lock.lock()
        state.enabled = false
        state.lock.unlock()
        scheduler.setEnabled(false)

        #expect(state.firstExited.wait(timeout: .now() + 3) == .success)
        Thread.sleep(forTimeInterval: 0.05)

        #expect(state.cancelledObserved == true)
        #expect(state.startedPaths == ["/first.braw"])
        #expect(scheduler.pendingCount == 0)
    }
}
