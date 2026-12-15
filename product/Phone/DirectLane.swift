import Foundation

/// When the phone's direct lane is open. The lane keeps both radios on the peer-to-peer
/// schedule, so it is requested only around use, given a few seconds to form, and stood
/// down for a growing pause when it does not form or keeps stalling.
@MainActor
final class DirectLane {
    /// How long after input the lane keeps the dense radio schedule for the next stroke.
    private static let warmth: Duration = .seconds(3)
    /// The lane is released after this long without input.
    private static let idleLimit: Duration = .seconds(10)
    /// A lane without a working route keeps the Mac's radio hopping for nothing, so it
    /// has this long to form, or to recover after a loss.
    private static let joinLimit: Duration = .seconds(4)
    /// How long a lane that was stood down is not requested again.
    private static let firstPause: Duration = .seconds(30)
    private static let longestPause: Duration = .seconds(300)
    /// A lane that stayed ready this long was worth opening.
    private static let steadyTime: Duration = .seconds(30)
    private let request: (_ open: Bool) -> Void
    private var client: DirectLaneClient?
    private var requested = false
    private var lastInput = ContinuousClock.now
    private var idleCheck: Task<Void, Never>?
    private var joinDeadline: Task<Void, Never>?
    private var retryAfter = ContinuousClock.now
    private var pause = firstPause
    /// When the route last became ready, while it still is.
    private var readySince: ContinuousClock.Instant?

    /// `request` asks the Mac, over the control session, to publish or withdraw its lane.
    init(request: @escaping (_ open: Bool) -> Void) {
        self.request = request
    }

    /// Starting peer discovery interrupts router reception. Once the lane has
    /// gone idle, use the available paths for the entire first stroke and
    /// request the lane between strokes. Keep a running lane warm immediately.
    func noteInput(betweenStrokes: Bool = false) {
        lastInput = .now
        client?.keepWarm(for: Self.warmth)
        guard !requested, lastInput >= retryAfter, betweenStrokes else { return }
        requested = true
        request(true)
        // The deadline runs from the request, so a Mac that never answers is released too.
        // The offer arms it again.
        armJoinDeadline()
        idleCheck?.cancel()
        idleCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled, let self, self.requested else { return }
                if self.lastInput.duration(to: .now) >= Self.idleLimit {
                    // No backoff. The next gesture boundary can reopen it.
                    self.release()
                    return
                }
            }
        }
    }

    /// The Mac published its lane and sent the offer inside the control session.
    func offered(_ offer: DirectOffer) {
        client?.stop()
        client = nil
        endReadyStretch()
        // An offer that crosses a release is for a lane the Mac has already withdrawn.
        guard requested else { return }
        armJoinDeadline()
        // An offer without a usable key joins nothing, and the deadline releases the request.
        guard let client = DirectLaneClient(offer) else { return }
        self.client = client
        client.onJoined = { [weak self, weak client] in
            guard let self, let client, self.client === client else { return }
            self.joinDeadline?.cancel()
            self.readySince = .now
            if self.lastInput.duration(to: .now) < Self.warmth { client.keepWarm(for: Self.warmth) }
        }
        client.onLost = { [weak self, weak client] in
            guard let self, let client, self.client === client else { return }
            self.endReadyStretch()
            self.armJoinDeadline()
        }
        client.onDegraded = { [weak self, weak client] in
            // The overlap with the other routes has ended at a pause or
            // failed to establish a healthy stretch of direct replies.
            guard let self, let client, self.client === client else { return }
            self.standDown()
        }
        client.join()
    }

    /// Offers one numbered input to the lane. False when the lane did not take it.
    func send(_ payload: Data) -> Bool {
        client?.send(payload) == true
    }

    /// The session is over. Nothing is sent to the Mac.
    func stop() {
        requested = false
        idleCheck?.cancel()
        idleCheck = nil
        joinDeadline?.cancel()
        joinDeadline = nil
        client?.stop()
        client = nil
        readySince = nil
    }

    private func armJoinDeadline() {
        joinDeadline?.cancel()
        joinDeadline = Task { [weak self] in
            do { try await Task.sleep(for: Self.joinLimit) } catch { return }
            guard !Task.isCancelled, let self, self.requested, self.client?.isJoined != true else { return }
            self.standDown()
        }
    }

    /// Releases a lane that is not paying its way and holds off the next request. The
    /// pause doubles with each stand-down, up to the longest, whether the lane failed to
    /// join or kept stalling. It starts over only once a lane has stayed ready for a while.
    private func standDown() {
        endReadyStretch()
        retryAfter = .now + pause
        pause = min(pause * 2, Self.longestPause)
        release()
    }

    private func release() {
        endReadyStretch()
        requested = false
        joinDeadline?.cancel()
        joinDeadline = nil
        idleCheck?.cancel()
        idleCheck = nil
        client?.stop()
        client = nil
        request(false)
    }

    /// The route is no longer ready, or the lane is going away.
    private func endReadyStretch() {
        if let readySince, readySince.duration(to: .now) >= Self.steadyTime { pause = Self.firstPause }
        readySince = nil
    }
}
