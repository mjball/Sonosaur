import Foundation
import Network

extension Discovery {

    /// Whether macOS's Local Network privacy setting (macOS 15 and later) is blocking Sonosaur.
    ///
    /// A blocked request fails just like a request to an address where nothing answers, so the
    /// sweep alone can't tell "no speakers here" from "not allowed to look". A Network framework
    /// connection can: when access is blocked it waits on a path whose unsatisfied reason is
    /// `.localNetworkDenied` (Apple TN3179, "Check for local network access").
    static func localNetworkAccessDenied(probing host: String) async -> Bool {
        let probe = LocalNetworkProbe(host: host)
        return await withCheckedContinuation { continuation in
            probe.start(continuation)
        }
    }
}

/// Opens one TCP connection and reports, once, whether macOS refused it for local network privacy.
private final class LocalNetworkProbe: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "sonosaur.local-network-probe")
    // Only touched on `queue`.
    private var continuation: CheckedContinuation<Bool, Never>?

    init(host: String) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: 1400, using: .tcp)
    }

    func start(_ continuation: CheckedContinuation<Bool, Never>) {
        queue.async {
            self.continuation = continuation
            self.connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    finish(denied: false)
                case .waiting, .failed:
                    if case .localNetworkDenied? = connection.currentPath?.unsatisfiedReason {
                        finish(denied: true)
                    } else {
                        finish(denied: false)
                    }
                default:
                    break
                }
            }
            self.connection.start(queue: self.queue)
            // Undecided permission (the alert is up) or a slow host: don't hold up the UI.
            self.queue.asyncAfter(deadline: .now() + 2) { self.finish(denied: false) }
        }
    }

    private func finish(denied: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(returning: denied)
    }
}
