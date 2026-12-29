import HummingbirdCore
import Logging
import NIOCore
import NIOHTTP1

/// The child channel of the server with a bound on a connection that has not sent a request yet: it is closed after
/// `timeout`, and at once when the server stops. Without it such a connection stays for as long as its client likes,
/// and a stopping server waits for it, because the upgrade handler of SwiftNIO reacts to neither.
///
/// Only the head of the first request is waited for: a long upload and an open WebSocket are not cut.
struct FirstRequestChannel<Base: ServerChildChannel>: ServerChildChannel {
    let base: Base
    let timeout: TimeAmount

    struct Value: ServerChildChannelValue {
        let inner: Base.Value
        var channel: any Channel { inner.channel }
    }

    func setup(channel: any Channel, logger: Logger) -> EventLoopFuture<Value> {
        let timeout = timeout
        return base.setup(channel: channel, logger: logger).flatMapThrowing { inner in
            // At the end of the pipeline, so behind the upgrade handler: what arrives here is a request.
            try channel.pipeline.syncOperations.addHandler(FirstRequestGuard(timeout: timeout))
            return Value(inner: inner)
        }
    }

    func handle(value: Value, logger: Logger) async {
        await base.handle(value: value.inner, logger: logger)
    }
}

/// Closes its connection unless a request comes in time. Stays in the pipeline and does nothing after that.
final class FirstRequestGuard: ChannelInboundHandler {
    typealias InboundIn = NIOAny
    typealias InboundOut = NIOAny

    private let timeout: TimeAmount
    private var waiting = true
    private var scheduled: Scheduled<Void>?

    init(timeout: TimeAmount) {
        self.timeout = timeout
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        scheduled = context.eventLoop.scheduleTask(in: timeout) { Self.giveUp(channel) }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        stopWaiting()
    }

    func channelInactive(context: ChannelHandlerContext) {
        stopWaiting()
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        stopWaiting()
        context.fireChannelRead(data)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is HTTPServerUpgradeEvents {
            stopWaiting()
        } else if event is ChannelShouldQuiesceEvent, waiting {
            Self.giveUp(context.channel)
        }
        context.fireUserInboundEventTriggered(event)
    }

    /// Tells the upgrade handler that nothing more comes: it closes the connection and gives up its result, which
    /// the server takes for an ordinary end. A plain close would be logged as an error every time.
    private static func giveUp(_ channel: any Channel) {
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)
    }

    private func stopWaiting() {
        waiting = false
        scheduled?.cancel()
        scheduled = nil
    }
}
