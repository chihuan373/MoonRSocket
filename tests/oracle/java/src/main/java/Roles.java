import io.rsocket.*;
import io.rsocket.core.*;
import io.rsocket.transport.netty.client.TcpClientTransport;
import io.rsocket.transport.netty.server.TcpServerTransport;
import io.rsocket.util.DefaultPayload;
import java.net.*;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import org.reactivestreams.*;
import reactor.core.publisher.*;
import reactor.util.retry.Retry;

public final class Roles {
    static final Duration WAIT = Duration.ofSeconds(10);
    static final String HOST = "127.0.0.1";
    static final List<String> inputs = List.of("", "hello", "x".repeat(2048));
    static String text(Payload p) {
        try { return p.getDataUtf8(); } finally { p.release(); }
    }
    static void check(boolean ok, String what) {
        if(!ok) throw new AssertionError(what);
    }
    static Process start(String file,String role,int port) throws Exception {
        return new ProcessBuilder(file,role,Integer.toString(port)).inheritIO().start();
    }
    static void finish(Process p) throws Exception {
        check(p.waitFor(28,TimeUnit.SECONDS) && p.exitValue()==0,"MoonBit peer failed");
    }
    static void javaServer(String file) throws Exception {
        List<String> fnf = new CopyOnWriteArrayList<>();
        RSocket responder = new RSocket() {
            public Mono<Void> fireAndForget(Payload p) { fnf.add(text(p)); return Mono.empty(); }
            public Mono<Payload> requestResponse(Payload p) {return Mono.just(DefaultPayload.create(text(p)));}
            public Flux<Payload> requestStream(Payload p) {
                String x=text(p);
                return Flux.just(DefaultPayload.create(x),DefaultPayload.create(x));
            }
            public Flux<Payload> requestChannel(Publisher<Payload> stream) {
                return Flux.from(stream).map(p->DefaultPayload.create(text(p)));
            }
        };
        var server=RSocketServer.create(SocketAcceptor.with(responder)).fragment(128)
                .bindNow(TcpServerTransport.create(HOST,0));
        try {
            Process p=start(file,"client",server.address().getPort());
            try {finish(p);} finally {if(p.isAlive())p.destroyForcibly();}
            check(fnf.equals(inputs),"Java FNF values");
            System.out.println("Java responder: 4 models x 3 payloads passed");
        } finally {server.dispose();}
    }
    static class Paused extends BaseSubscriber<Payload> {
        final CountDownLatch latch=new CountDownLatch(1);
        protected void hookOnSubscribe(Subscription s){request(1);}
        protected void hookOnNext(Payload item){if(text(item).equals("pause"))latch.countDown();}
    }
    static void javaClient(String file) throws Exception {
        int port;
        try(ServerSocket tmp=new ServerSocket(0,1,InetAddress.getByName(HOST))){port=tmp.getLocalPort();}
        Process p=start(file,"server",port);
        try {
            CountDownLatch metadata=new CountDownLatch(1);
            RSocket listener=new RSocket(){
                public Mono<Void> metadataPush(Payload msg) {
                    try {
                        if(msg.hasMetadata() && msg.metadata().readableBytes()==2 &&
                           msg.metadata().getUnsignedShort(0)==255) metadata.countDown();
                    } finally {msg.release();}
                    return Mono.empty();
                }
            };
            RSocket c=RSocketConnector.create().acceptor(SocketAcceptor.with(listener)).fragment(128)
                    .connect(TcpClientTransport.create(HOST,port))
                    .retryWhen(Retry.fixedDelay(30,Duration.ofMillis(100))).block(WAIT);
            try {
                for(String x:inputs){
                    c.fireAndForget(DefaultPayload.create(x)).block(WAIT);
                    check(x.equals(c.requestResponse(DefaultPayload.create(x)).map(Roles::text).block(WAIT)),"rpc");
                    check(List.of(x,x).equals(c.requestStream(DefaultPayload.create(x))
                          .map(Roles::text).collectList().block(WAIT)),"stream");
                    check(List.of(x,"end").equals(c.requestChannel(Flux.just(DefaultPayload.create(x),DefaultPayload.create("end")))
                          .map(Roles::text).collectList().block(WAIT)),"channel");
                }
                Paused a=new Paused(), b=new Paused();
                c.requestStream(DefaultPayload.create("pause")).subscribe(a);
                c.requestStream(DefaultPayload.create("pause")).subscribe(b);
                check(a.latch.await(3,TimeUnit.SECONDS) && b.latch.await(3,TimeUnit.SECONDS),"pause");
                c.metadataPush(DefaultPayload.create(new byte[0],new byte[]{0,-1})).block(WAIT);
                check(metadata.await(3,TimeUnit.SECONDS),"metadata");
                a.cancel();
                b.cancel();
                // A succeeding request provides an ordered barrier after both CANCEL frames.
                c.fireAndForget(DefaultPayload.create("barrier")).block(WAIT);
                check("barrier".equals(c.requestResponse(DefaultPayload.create("barrier")).map(Roles::text).block(WAIT)),"barrier");
            } finally {c.dispose();}
            finish(p);
            System.out.println("Java requester: 4 models x 3 payloads, two paused streams, binary METADATA_PUSH and CANCEL passed");
        } finally {if(p.isAlive())p.destroyForcibly();}
    }
    public static void main(String[] args) throws Exception {
        javaServer(args[0]);
        javaClient(args[0]);
    }
}
