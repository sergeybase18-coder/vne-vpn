package com.vne.vpn.probe;

import android.app.Activity;
import android.app.Instrumentation;
import android.os.Bundle;
import java.io.InputStream;
import java.net.URL;
import javax.net.ssl.HttpsURLConnection;

// Separate UID and no protected sockets: every request follows Android's VPN
// routing exactly as an ordinary user application does. CI-only, never shipped.
public final class TunnelProbe extends Instrumentation {
    private Bundle args;
    @Override public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        args = arguments;
        start();
    }
    @Override public void onStart() {
        Bundle result = new Bundle();
        boolean reachable = false;
        int bytes = 0;
        HttpsURLConnection connection = null;
        try {
            connection = (HttpsURLConnection) new URL(args.getString("url")).openConnection();
            connection.setConnectTimeout(3000);
            connection.setReadTimeout(3000);
            connection.setUseCaches(false);
            if (connection.getResponseCode() == 200) {
                try (InputStream input = connection.getInputStream()) {
                    byte[] buffer = new byte[8192];
                    int count;
                    while ((count = input.read(buffer)) != -1) bytes += count;
                }
                reachable = bytes >= Integer.parseInt(args.getString("min_bytes", "1"));
            }
        } catch (Exception error) {
            result.putString("error", error.getClass().getSimpleName());
            result.putString("errorDetail", error.toString());
        } finally {
            if (connection != null) connection.disconnect();
        }
        result.putString("reachable", Boolean.toString(reachable));
        result.putString("bytes", Integer.toString(bytes));
        finish(Activity.RESULT_OK, result);
    }
}
