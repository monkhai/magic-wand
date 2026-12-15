import CryptoKit
import Foundation
import Network

/// Negative control for a local companion before the phone connects. Only a
/// TLS rejection counts. A missing service or a busy receiver is inconclusive.
@main enum WrongKey {
    static func main() {
        guard CommandLine.arguments.count == 2,
              let port = NWEndpoint.Port(CommandLine.arguments[1]) else {
            print("Usage: WrongKey <local MagicWand listener port>")
            exit(2)
        }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let connection = NWConnection(to: endpoint, using: ControlLink.parameters(key: key))
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed(.tls), .waiting(.tls):
                print("Rejected the mismatched key during TLS.")
                exit(0)
            case .ready:
                print("Unexpected handshake success.")
                exit(1)
            case .failed(let error):
                print("Inconclusive: \(error)")
                exit(2)
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            print("No TLS verdict.")
            exit(2)
        }
        withExtendedLifetime(connection) { dispatchMain() }
    }
}
