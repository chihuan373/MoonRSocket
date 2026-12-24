import io.netty.buffer.*;
import io.rsocket.frame.*;
import java.nio.file.*;
import java.util.List;

public final class Differential {
    static final ByteBufAllocator A = ByteBufAllocator.DEFAULT;
    static ByteBuf bytes(int seed, int size, int stride) {
        byte[] b = new byte[size];
        for (int j=0;j<size;j++) b[j]=(byte)(seed+j*stride);
        return Unpooled.wrappedBuffer(b);
    }
    static ByteBuf encode(int i, int seed) {
        int id=2*(seed%100000)+1, n=seed%65534+1;
        ByteBuf m=bytes(seed,seed%17+1,13), d=bytes(seed,seed%71,17);
        return switch (i%14) {
            case 0 -> RequestResponseFrameCodec.encode(A,id,false,m,d);
            case 1 -> RequestFireAndForgetFrameCodec.encode(A,id,false,m,d);
            case 2 -> RequestStreamFrameCodec.encode(A,id,false,n,m,d);
            case 3 -> RequestChannelFrameCodec.encode(A,id,false,seed%2==0,n,m,d);
            case 4 -> RequestNFrameCodec.encode(A,id,n);
            case 5 -> PayloadFrameCodec.encode(A,id,false,seed%2==1,true,m,d);
            case 6 -> LeaseFrameCodec.encode(A,n,id,m);
            case 7 -> MetadataPushFrameCodec.encode(A,m);
            case 8 -> KeepAliveFrameCodec.encode(A,true,seed,d);
            case 9 -> ResumeFrameCodec.encode(A,m,seed,n);
            case 10 -> ResumeOkFrameCodec.encode(A,seed);
            case 11 -> ExtensionFrameCodec.encode(A,id,n,m,d);
            case 12 -> RequestResponseFrameCodec.encode(A,id,true,m,d);
            default -> CancelFrameCodec.encode(A,id);
        };
    }
    public static void main(String[] args) throws Exception {
        List<String> lines=Files.readAllLines(Path.of(args[0]));
        if (lines.size()!=11100) throw new AssertionError("corpus length "+lines.size());
        long state=373;
        for(int i=0;i<10100;i++){
            state=(state*48271)%2147483647;
            int seed=i<100?i+1:(int)state;
            ByteBuf f=encode(i,seed);
            ByteBuf tcp=FrameLengthCodec.encode(A,f.readableBytes(),f);
            try {
                String expected=ByteBufUtil.hexDump(tcp);
                if(!expected.equals(lines.get(i)))
                    throw new AssertionError("row="+i+" seed="+seed+" java="+expected+" moon="+lines.get(i));
                ByteBuf input=Unpooled.wrappedBuffer(ByteBufUtil.decodeHexDump(lines.get(i)));
                try {
                    if(FrameLengthCodec.length(input)!=input.readableBytes()-3)
                        throw new AssertionError("length "+i);
                    ByteBuf b=input.slice(3,input.readableBytes()-3);
                    if(FrameHeaderCodec.nativeFrameType(b)==FrameType.REQUEST_CHANNEL &&
                            RequestChannelFrameCodec.initialRequestN(b)!=seed%65534+1)
                        throw new AssertionError("channel "+i);
                } finally { input.release(); }
            } finally { tcp.release(); }
        }
        for(int i=0;i<1000;i++){
            ByteBuf b=Unpooled.wrappedBuffer(ByteBufUtil.decodeHexDump(lines.get(10100+i)));
            try {
                RequestNFrameCodec.requestN(b);
                throw new AssertionError("accepted truncated REQUEST_N "+i);
            } catch(IndexOutOfBoundsException expected) {
                // The reference codec needs all four bytes of the count.
            } finally { b.release(); }
        }
        System.out.println("seed 373: 100 fixed + 10000 generated packets matched, 1000 truncated REQUEST_N rejected");
    }
}
