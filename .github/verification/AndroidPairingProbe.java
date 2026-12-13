package app.omux.android;

import java.io.IOException;
import java.net.ConnectException;
import java.net.NoRouteToHostException;
import java.net.SocketTimeoutException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;

final class AndroidPairingProbe {
    private static final String FIXTURE_TITLE = "Omux Pairing Fixture";

    public static void main(String[] args) throws Exception {
        Path state = Path.of(args[0]);
        verify(state, "direct");
        verify(state, "alternate");
    }

    private static void verify(Path state, String phase) throws Exception {
        Files.createFile(state.resolve("start-" + phase));
        Path link = state.resolve("link-" + phase);
        awaitFixture(link);
        Pairing pairing = Pairing.parse(Files.readString(link).trim());
        if (phase.equals("alternate")) {
            Pairing unreachable = new Pairing("127.0.0.2", pairing.port(), pairing.key(), true);
            try (TerminalClient first = new TerminalClient()) {
                try {
                    first.connect(unreachable);
                    throw new AssertionError("The unreachable address connected.");
                } catch (ConnectException | NoRouteToHostException | SocketTimeoutException expected) {
                    String hint = PairingFeedback.forConnectionFailure(expected);
                    if (!hint.contains("Wi-Fi or Tailscale")) throw new AssertionError("No reachability guidance.");
                    System.out.println("PASS unreachable address failed and gave reachability guidance.");
                }
            }
        }
        try (TerminalClient client = new TerminalClient()) {
            var credential = client.connect(pairing, code -> {
                try {
                    Files.writeString(state.resolve("code-" + phase), code);
                } catch (IOException failure) {
                    throw new IllegalStateException("Could not pass the fixture approval code.", failure);
                }
            });
            if (credential.invitation()) throw new AssertionError("Client did not redeem the invitation.");
            var list = client.sessions();
            if (list.size() != 1 || !list.get(0).title().equals(FIXTURE_TITLE) || !list.get(0).running()) {
                throw new AssertionError("Mac fixture terminal missing from the list.");
            }
            awaitFixture(state.resolve("authenticated-" + phase));
            Files.createFile(state.resolve("done-" + phase));
            System.out.println("PASS " + phase + " authenticated and returned the running fixture terminal.");
        }
    }

    private static void awaitFixture(Path file) throws Exception {
        long end = System.nanoTime() + Duration.ofSeconds(25).toNanos();
        while (!Files.isRegularFile(file) && System.nanoTime() < end) Thread.sleep(100);
        if (!Files.isRegularFile(file)) throw new AssertionError("Fixture did not reach " + file.getFileName());
    }
}
