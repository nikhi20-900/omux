package app.omux.android;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Intent;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.TextView;

import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Predicate;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class PairingUiProbe extends Instrumentation {
    private static final String CODE_FILE = "/data/local/tmp/omux-pairing-code";
    private static final Pattern CODE = Pattern.compile("Enter this code in Mobile Access on your Mac: ([0-9]{6})");
    private static final String UNREACHABLE = "Couldn’t reach the Mac. Check Wi-Fi or Tailscale and make sure Mobile Access is on.";
    private Bundle options;

    @Override public void onCreate(Bundle args) {
        super.onCreate(args);
        options = args;
        start();
    }

    @Override public void onStart() {
        Bundle result = new Bundle();
        try {
            exercise();
            result.putString("stream", "\nPASS Android displayed the Mac fixture terminal.\n");
            finish(Activity.RESULT_OK, result);
        } catch (Throwable problem) {
            String marker = problem instanceof AssertionError ? problem.getMessage() : problem.getClass().getSimpleName();
            result.putString("stream", "\nFAIL " + marker + "\n");
            finish(Activity.RESULT_CANCELED, result);
        }
    }

    private void exercise() throws Exception {
        Intent intent = new Intent(Intent.ACTION_MAIN).setClassName("app.omux.android", "app.omux.android.MainActivity");
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        Activity activity = startActivitySync(intent);
        click(activity, "Add Device");
        String link = options.getString("link");
        if ("true".equals(options.getString("alternate"))) {
            connect(activity, link.replace("host=10.0.2.2", "host=127.0.0.1"));
            waitFor(activity, UNREACHABLE, v -> text(v).equals(UNREACHABLE));
            waitFor(activity, "Add Device", v -> text(v).equals("Add Device"));
        }
        connect(activity, link);
        View label = waitFor(activity, "Android pairing code", v -> CODE.matcher(text(v)).matches());
        AtomicReference<String> code = new AtomicReference<>();
        runOnMainSync(() -> {
            Matcher match = CODE.matcher(text(label));
            if (match.matches()) code.set(match.group(1));
        });
        if (code.get() == null) throw new AssertionError("Pairing confirmation was unavailable.");
        try (ParcelFileDescriptor descriptor = getUiAutomation().executeShellCommand(
                "printf '%s' " + code.get() + " > " + CODE_FILE);
             var input = new ParcelFileDescriptor.AutoCloseInputStream(descriptor)) {
            while (input.read() != -1) { }
        }
        waitFor(activity, "Terminals heading", v -> text(v).equals("Terminals"));
        waitFor(activity, "terminal count", v -> text(v).equals("1 terminal on your Mac"));
        waitFor(activity, "fixture terminal row", v -> text(v).equals("Omux Pairing Fixture"));
        long deadline = SystemClock.uptimeMillis() + 30_000;
        while (SystemClock.uptimeMillis() < deadline) {
            try (var input = new ParcelFileDescriptor.AutoCloseInputStream(getUiAutomation().executeShellCommand(
                    "cat /data/local/tmp/omux-pairing-ack 2>/dev/null"))) {
                if (input.read() == '1') return;
            }
            SystemClock.sleep(200);
        }
        throw new AssertionError("Timed out waiting for Mac host acknowledgement.");
    }

    private void connect(Activity activity, String link) {
        View field = waitFor(activity, "pairing link field", v -> v instanceof EditText && v.isEnabled());
        runOnMainSync(() -> ((EditText) field).setText(link));
        click(activity, "Connect");
    }

    private void click(Activity activity, String label) {
        View button = waitFor(activity, label + " button", view -> view.isClickable() && text(view).equals(label));
        runOnMainSync(button::performClick);
    }

    private View waitFor(Activity activity, String description, Predicate<View> matches) {
        long deadline = SystemClock.uptimeMillis() + 60_000;
        AtomicReference<View> result = new AtomicReference<>();
        do {
            runOnMainSync(() -> result.set(find(activity.getWindow().getDecorView(), matches)));
            if (result.get() != null) return result.get();
            SystemClock.sleep(100);
        } while (SystemClock.uptimeMillis() < deadline);
        throw new AssertionError("Timed out waiting for " + description + ".");
    }

    private static String text(View view) {
        return view instanceof TextView text ? text.getText().toString() : "";
    }

    private static View find(View view, Predicate<View> matches) {
        if (view.getVisibility() != View.VISIBLE) return null;
        if (matches.test(view)) return view;
        if (view instanceof ViewGroup group) {
            for (int i = 0; i < group.getChildCount(); i++) {
                View child = find(group.getChildAt(i), matches);
                if (child != null) return child;
            }
        }
        return null;
    }
}
