import Foundation

@main
struct ProbeSessionTests {
    @MainActor
    static func main() async {
        var events: [String] = []
        let session = ProbeSession<String>()
        func observe(_ event: ProbeSession<String>.Event) {
            switch event {
            case .inspecting: events.append("inspecting")
            case .finished(let result): events.append(result)
            }
        }

        // Hold the worker across teardown and drain delivery before asserting.
        let gate = DispatchSemaphore(value: 0)
        let first = session.start(operation: {
            gate.wait()
            return "late"
        }, onEvent: observe)
        session.close()
        session.close()
        gate.signal()
        await first.value
        precondition(events == ["inspecting"])

        let stale = session.start(operation: { "stale" }, onEvent: observe)
        let live = session.start(operation: { "current" }, onEvent: observe)
        await stale.value
        await live.value
        precondition(events == ["inspecting", "inspecting", "inspecting", "current"])
        print("PASS main-actor delivery, teardown and replacement")

        #if PLIMS_BRIDGE
        let valid = CommandLine.arguments[1]
        let invalid = CommandLine.arguments[2]
        let late = session.start(operation: {
            switch probeImage(path: valid) {
            case .success(let info):
                precondition(info.width == 3 && info.height == 2 && info.transparent)
                return "late image"
            case .failure:
                preconditionFailure("valid bridge fixture failed")
            }
        }, onEvent: observe)
        session.close()
        await late.value
        precondition(events.last == "inspecting")

        let corrupt = session.start(operation: {
            switch probeImage(path: invalid) {
            case .failure(let code): return code
            case .success: preconditionFailure("corrupt bridge fixture accepted")
            }
        }, onEvent: observe)
        await corrupt.value
        precondition(events.suffix(3) == ["inspecting", "inspecting", "corrupt_media"])
        print("PASS UniFFI metadata, teardown and typed error delivery")
        #endif
    }
}
