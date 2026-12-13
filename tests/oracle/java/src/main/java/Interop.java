import io.rsocket.*;
import io.rsocket.core.RSocketServer;
import io.rsocket.exceptions.ApplicationErrorException;
import io.rsocket.transport.netty.server.TcpServerTransport;
import io.rsocket.util.DefaultPayload;
import java.nio.file.*;
import java.time.Duration;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import reactor.core.publisher.*;

// A genuine rsocket-java responder. Exercise the native client as a child so
// that the listener is ready before we hand over the ephemeral loopback port.
public final class Interop {
    public static void main(String[] args) throws Exception {
        if (args.length != 1) throw new IllegalArgumentException("expected path to demo executable");
        var sent = new AtomicInteger();
        var cancelled = new CountDownLatch(1);
        var calls = new AtomicInteger();
        RSocket handler = new RSocket() {
            @Override public Flux<Payload> requestStream(Payload p) {
                String topic = p.getDataUtf8();
                p.release();
                if (!"prices".equals(topic)) return Flux.error(new IllegalArgumentException(topic));
                return Flux.just("A","B","C","D","E")
                    .<Payload>map(v -> DefaultPayload.create(v))
                    .doOnNext(item -> sent.incrementAndGet())
                    .doOnCancel(cancelled::countDown);
            }
            @Override public Mono<Payload> requestResponse(Payload p) {
                String value = p.getDataUtf8();
                p.release();
                calls.incrementAndGet();
                return switch (value) {
                    case "ping" -> sent.get()==2 ? Mono.just(DefaultPayload.create("pong"))
                            : Mono.error(new IllegalStateException("demand exceeded"));
                    case "empty" -> Mono.empty();
                    case "fail" -> Mono.error(new ApplicationErrorException("bad"));
                    default -> Mono.error(new IllegalArgumentException(value));
                };
            }
        };
        var server = RSocketServer.create(SocketAcceptor.with(handler))
                .bindNow(TcpServerTransport.create("127.0.0.1",0));
        try {
            var demo = Path.of(args[0]).toAbsolutePath();
            var process = new ProcessBuilder(demo.toString(), Integer.toString(server.address().getPort()))
                    .inheritIO().start();
            try {
                if (!process.waitFor(25,TimeUnit.SECONDS) || process.exitValue()!=0)
                    throw new AssertionError("native demo failed or timed out");
            } finally {
                if (process.isAlive()) process.destroyForcibly();
            }
            if (!cancelled.await(3,TimeUnit.SECONDS) || sent.get()!=4 || calls.get()!=3)
                throw new AssertionError("sent="+sent+" calls="+calls+" cancel="+cancelled.getCount());
            System.out.println("rsocket-java 1.1.5: 4/5 items sent, CANCEL observed, 3 unary calls verified");
        } finally {
            server.dispose();
            server.onClose().block(Duration.ofSeconds(3));
        }
    }
}
