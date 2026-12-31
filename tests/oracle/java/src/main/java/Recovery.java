import io.rsocket.Payload;
import io.rsocket.RSocket;
import io.rsocket.core.RSocketServer;
import io.rsocket.core.Resume;
import io.rsocket.lease.Lease;
import io.rsocket.transport.netty.server.TcpServerTransport;
import io.rsocket.util.DefaultPayload;
import java.time.Duration;
import java.util.concurrent.atomic.AtomicInteger;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

/** Real rsocket-java session state, independent of the MoonBit replay journal. */
public final class Recovery {
    private static void verify(String executable, boolean resume) throws Exception {
        String mode = resume ? "resume" : "lease";
        AtomicInteger setups = new AtomicInteger();
        AtomicInteger subscriptions = new AtomicInteger();
        AtomicInteger items = new AtomicInteger();
        AtomicInteger barriers = new AtomicInteger();
        RSocket handler = new RSocket() {
            @Override public Flux<Payload> requestStream(Payload request) {
                Roles.check(mode.equals(Roles.text(request)), "stream name");
                return Flux.just("one", "two")
                        .doOnSubscribe(s -> subscriptions.incrementAndGet())
                        .doOnNext(ignored -> items.incrementAndGet())
                        .map(DefaultPayload::create);
            }

            @Override public Mono<Payload> requestResponse(Payload request) {
                Roles.check("barrier".equals(Roles.text(request)) && resume, "unexpected RPC");
                Roles.check(items.get() == 2, "RPC before resumed delivery");
                barriers.incrementAndGet();
                return Mono.just(DefaultPayload.create("ok"));
            }
        };
        RSocketServer builder = RSocketServer.create((setup, peer) -> {
            setups.incrementAndGet();
            return Mono.just(handler);
        });
        if (resume) {
            builder.resume(new Resume().sessionDuration(Duration.ofSeconds(20)));
        } else {
            builder.lease(spec -> spec.sender(() ->
                    Flux.just(Lease.create(Duration.ofSeconds(30), 1))));
        }
        var server = builder.bindNow(TcpServerTransport.create(Roles.HOST, 0));
        try {
            Process child = Roles.start(executable, mode, server.address().getPort());
            try {
                Roles.finish(child);
            } finally {
                if (child.isAlive()) child.destroyForcibly();
            }
            Roles.check(setups.get() == 1 && subscriptions.get() == 1, "duplicate setup or stream");
            Roles.check(items.get() == 2 && barriers.get() == (resume ? 1 : 0), "delivery count");
            System.out.printf("Java %s: setups=%d subscriptions=%d items=%d RPCs=%d%n",
                    mode, setups.get(), subscriptions.get(), items.get(), barriers.get());
        } finally {
            server.dispose();
            server.onClose().block(Roles.WAIT);
        }
    }

    public static void main(String[] args) throws Exception {
        verify(args[0], false);
        verify(args[0], true);
    }
}
