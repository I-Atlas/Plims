import Foundation

private enum Outcome: Sendable {
    case image(width: UInt32, height: UInt32, bytes: UInt64, transparent: Bool, type: String)
    case failure(String)

    static func inspect(_ path: String) -> Self {
        switch probeImage(path: path) {
        case .success(let info):
            .image(width: info.width, height: info.height, bytes: info.bytes,
                   transparent: info.transparent, type: info.mediaType)
        case .failure(let code):
            .failure(code)
        }
    }
}

@main
struct PlimsHost {
    @MainActor
    static func main() async {
        if CommandLine.arguments.count == 1 || CommandLine.arguments[1].hasPrefix("-psn_") {
            DesktopApp.run()
            return
        }
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("Usage: Plims [local PNG, JPEG or WebP]\n".utf8))
            exit(2)
        }
        let session = ProbeSession<Outcome>()
        let path = CommandLine.arguments[1]
        var status: Int32 = 3
        let delivery = session.start(operation: { Outcome.inspect(path) }) { event in
            switch event {
            case .inspecting:
                break
            case .finished(.image(let width, let height, let bytes, let transparent, let type)):
                print("\(type) \(width)x\(height) (\(bytes) bytes, transparency: \(transparent))")
                status = 0
            case .finished(.failure(let code)):
                FileHandle.standardError.write(Data("\(code)\n".utf8))
            }
        }
        await delivery.value
        session.close()
        exit(status)
    }
}
