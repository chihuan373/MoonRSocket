# RSocket Java cross-check

Requires JDK 17, Maven 3.9, MoonBit and a C compiler. Maven resolves the two Apache-2.0 [rsocket-java 1.1.5](https://github.com/rsocket/rsocket-java/releases/tag/1.1.5) dependencies declared in [pom.xml](../oracle/java/pom.xml). The first Maven run needs dependency access. Use the repository root, preferably a path without spaces.

1. Run the [codec cross-check](../../README.md#codec-cross-check). Each line in [frames.txt](../fixtures/frames.txt) is a case name, unprefixed frame hex and complete TCP hex. [Vectors.java](../oracle/java/src/main/java/Vectors.java) builds these with the official frame codecs and FrameLengthCodec. With the MoonBit output as its argument it compares each row, checks the prefix, and decodes the received fields. The [MoonBit generator](../../examples/vectors/main.mbt) independently encodes and decodes the same cases. Differences fail at the first mismatching row.
2. Run [Interop.java](../oracle/java/src/main/java/Interop.java) as follows. It binds a Java server to an ephemeral loopback port and launches the executable with that port. The child has a 15-second deadline. The Java process checks item counts at the paused RPC and at cancellation, independently observes CANCEL and verifies three unary calls. A blocked stream must not prevent the RPC from completing.

While the subscription has no remaining credit, the MoonBit client pushes `region=cn` on stream 0. The Java handler validates the metadata and empty data section, then sends its own push with `schema=2`. The client checks the event before it issues the concurrent RPC. This ordering belongs to the test application. No protocol acknowledgement is required.

### POSIX shell

```sh
moon build --target native
client="$PWD/_build/native/debug/build/cmd/demo/demo"
if [ -x "$client.exe" ]; then client="$client.exe"; fi
mvn -q -f tests/oracle/java/pom.xml compile exec:java -Dexec.mainClass=Interop "-Dexec.args=$client"
```

### PowerShell 7

```powershell
moon run --target wasm --deny-warn examples/vectors | Set-Content -Encoding utf8NoBOM vectors.tmp
mvn.cmd -q -f tests/oracle/java/pom.xml compile exec:java "-Dexec.mainClass=Vectors" "-Dexec.args=$PWD/vectors.tmp"
moon build --target native
$client = (Resolve-Path _build/native/debug/build/cmd/demo/demo.exe).Path
mvn.cmd -q -f tests/oracle/java/pom.xml compile exec:java "-Dexec.mainClass=Interop" "-Dexec.args=$client"
```

### Expected independent confirmation

```text
rsocket-java 1.1.5: METADATA_PUSH received region=cn, sent schema=2
rsocket-java 1.1.5: 4/5 items sent, CANCEL observed, 3 unary calls verified
```

The MoonBit responder separately asserts that C cannot be sent without the second grant. These checks use event boundaries, not timing guesses. If the Java step is unavailable, report it as unverified even if all offline tests pass.

## Deterministic differential corpus

Run from the root with JDK 17, Maven and MoonBit:

```sh
moon run --target wasm --deny-warn examples/differential > _build/diff.txt
head -100 _build/diff.txt | diff -u tests/fixtures/fixed.hex -
mvn -B -ntp -q -f tests/oracle/java/pom.xml compile exec:java -Dexec.mainClass=Differential "-Dexec.args=$PWD/_build/diff.txt"
```

Rows 0–99 are frozen TCP packets. Rows 100–10099 use the same seed (373) but independent encoders in Java and MoonBit. Each MoonBit frame round-trips, and the reference packets must match byte for byte. The last 1,000 rows are distinct truncated REQUEST_N bodies without transport prefixes. Both decoders must reject these. Replay a mismatch by row and seed from the exception. This negative corpus tests one failure family, not arbitrary malformed traffic.

## Role reversal

Build native targets, then run the two real TCP directions from the project root:

```sh
moon build --target native
mvn -B -ntp -q -f tests/oracle/java/pom.xml compile exec:java -Dexec.mainClass=Roles "-Dexec.args=$PWD/_build/native/debug/build/cmd/peer/peer"
```

The [Java harness](../oracle/java/src/main/java/Roles.java) starts the [native peer](../../cmd/peer/main.mbt) as both a client and a server. The 24 combinations are four models × two directions × empty, short and 2 KiB payloads. Java fragments at 128 bytes and the MoonBit client at 256. The Java client also pauses two subscriptions, exchanges the binary metadata 00 ff, cancels both, and checks an ordered RPC barrier. A lost cancellation fails the process.

## Regressions

Run `moon test regression_wbtest.mbt` for the 10,000-cycle seeded trace, malformed fields, peer ID wrap and interrupted fragments. Before the fixes the last two cases failed: after ID exhaustion a valid new ID was rejected, and producer cancellation discarded the bytes but left the requester active. The TCP test suite also runs batches of 1, 16, 64 and 128 pending calls with reversed replies.

## Lease and resume

Start two independent rsocket-java 1.1.5 servers in sequence with the [Recovery harness](../oracle/java/src/main/java/Recovery.java). Each launches the [MoonBit client](../../cmd/peer/recovery.mbt) on a dynamically assigned loopback port.

```sh
moon build --target native
peer="$PWD/_build/native/debug/build/cmd/peer/peer"
if [ -x "$peer.exe" ]; then peer="$peer.exe"; fi
mvn -B -ntp -q -f tests/oracle/java/pom.xml compile org.codehaus.mojo:exec-maven-plugin:3.5.0:java -Dexec.mainClass=Recovery "-Dexec.args=$peer"
```

```text
Java lease: setups=1 subscriptions=1 items=2 RPCs=0
Java resume: setups=1 subscriptions=1 items=2 RPCs=1
```

A single Java lease admits one stream. MoonBit rejects another request locally with NoLease and still grants the second item on the original stream.

The second server enables resumption. After the first item, the client records a REQUEST_N and closes the socket before the grant reaches TCP. The replacement socket must resume the original subscription and replay that grant. The second item cannot flow without credit. A successful unary call on the next odd ID checks that the connection remains usable. The Java counters reject duplicate subscriptions and a second SETUP. This test covers a lost grant with a Java responder. Combined lease and resume negotiation, expiry and rejection remain MoonBit peer tests.
