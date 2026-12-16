import io.netty.buffer.*;
import io.rsocket.frame.*;
import java.nio.file.*;
import java.util.*;

// The Java side uses the published codecs for both directions. No hand-built frames.
public final class Vectors {
    static final ByteBufAllocator ALLOC = ByteBufAllocator.DEFAULT;
    static final List<String> rows = new ArrayList<>();
    static List<String> input;
    static void check(boolean ok) {
        if (!ok) throw new AssertionError("Mismatch at row " + (rows.size()+1));
    }
    static ByteBuf bytes(String hex) {
        return hex == null ? null : Unpooled.wrappedBuffer(ByteBufUtil.decodeHexDump(hex));
    }
    static void vector(String name, ByteBuf frame, java.util.function.Consumer<ByteBuf> verify) {
        String body = ByteBufUtil.hexDump(frame);
        ByteBuf packet = FrameLengthCodec.encode(ALLOC, frame.readableBytes(), frame);
        String tcp = ByteBufUtil.hexDump(packet);
        packet.release();
        String row = name + " " + body + " " + tcp;
        if (input != null) {
            String actual = input.get(rows.size());
            check(row.equals(actual));
            ByteBuf received = bytes(actual.split(" ")[2]);
            try {
                check(FrameLengthCodec.length(received) == received.readableBytes()-3);
                verify.accept(received.slice(3, received.readableBytes()-3));
            } finally { received.release(); }
        }
        rows.add(row);
    }
    static void rpc(String name, int id, boolean request, String meta, String data) {
        ByteBuf f = request
            ? RequestResponseFrameCodec.encode(ALLOC,id,false,bytes(meta),bytes(data))
            : PayloadFrameCodec.encode(ALLOC,id,false,true,true,bytes(meta),bytes(data));
        vector(name, f, b -> {
            check(FrameHeaderCodec.streamId(b) == id);
            check(FrameHeaderCodec.nativeFrameType(b) == (request ? FrameType.REQUEST_RESPONSE : FrameType.PAYLOAD));
            check(FrameHeaderCodec.hasMetadata(b) == (meta != null));
            if (!request) check(FrameHeaderCodec.hasComplete(b));
            if (meta != null) check(meta.equals(ByteBufUtil.hexDump(request ?
                    RequestResponseFrameCodec.metadata(b) : PayloadFrameCodec.metadata(b))));
            check(data.equals(ByteBufUtil.hexDump(request ?
                    RequestResponseFrameCodec.data(b) : PayloadFrameCodec.data(b))));
        });
    }
    public static void main(String[] args) throws Exception {
        if (args.length == 1) input = Files.readAllLines(Path.of(args[0]));
        rpc("request",1,true,null,"70696e67");
        rpc("empty-meta",3,true,"","61");
        rpc("binary",5,true,"00ff","80");
        rpc("empty",7,true,null,"");
        rpc("reply",1,false,null,"706f6e67");
        rpc("reply-meta",3,false,"6d","");
        String mime = "application/octet-stream";
        vector("setup", SetupFrameCodec.encode(ALLOC,false,20000,90000,mime,mime,
                io.rsocket.util.DefaultPayload.create("")), b -> {
            check(SetupFrameCodec.isSupportedVersion(b));
            check(SetupFrameCodec.keepAliveInterval(b)==20000 && SetupFrameCodec.keepAliveMaxLifetime(b)==90000);
            check(mime.equals(SetupFrameCodec.dataMimeType(b)));
        });
        vector("ping", KeepAliveFrameCodec.encode(ALLOC,true,0,bytes("78")),
                b -> check(KeepAliveFrameCodec.respondFlag(b) && KeepAliveFrameCodec.lastPosition(b)==0));
        vector("stream", RequestStreamFrameCodec.encode(ALLOC,1,false,2,null,bytes("71")),
                b -> check(RequestStreamFrameCodec.initialRequestN(b)==2));
        vector("more", RequestNFrameCodec.encode(ALLOC,1,2), b -> check(RequestNFrameCodec.requestN(b)==2));
        vector("item", PayloadFrameCodec.encode(ALLOC,1,false,false,true,null,bytes("41")),
                b -> check(!FrameHeaderCodec.hasComplete(b) && PayloadFrameCodec.data(b).getByte(0)==65));
        vector("complete", PayloadFrameCodec.encodeComplete(ALLOC,1), b -> check(FrameHeaderCodec.hasComplete(b)));
        vector("cancel", CancelFrameCodec.encode(ALLOC,1), b -> {
            check(FrameHeaderCodec.nativeFrameType(b) == FrameType.CANCEL);
            check(FrameHeaderCodec.streamId(b)==1);
        });
        vector("error", ErrorFrameCodec.encode(ALLOC,3,new io.rsocket.exceptions.ApplicationErrorException("bad")),
                b -> check(ErrorFrameCodec.errorCode(b)==0x201 && "bad".equals(ErrorFrameCodec.dataUtf8(b))));
        vector("metadata-push", MetadataPushFrameCodec.encode(ALLOC,bytes("00ff01")), b -> {
            check(FrameHeaderCodec.streamId(b)==0 && FrameHeaderCodec.hasMetadata(b));
            check(FrameHeaderCodec.nativeFrameType(b)==FrameType.METADATA_PUSH);
            check("00ff01".equals(ByteBufUtil.hexDump(MetadataPushFrameCodec.metadata(b))));
        });
        if (input != null) check(input.size()==rows.size());
        rows.forEach(System.out::println);
    }
}
