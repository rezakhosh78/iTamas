package com.itamas;

import android.app.RemoteInput;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Bundle;

/** Receives inline notification RemoteInput (pairing code or 5-digit connect port) reliably on Android 11-16. */
public final class DirectPairingReplyReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (context == null || intent == null) return;
        String action = intent.getAction();
        Bundle results = RemoteInput.getResultsFromIntent(intent);
        String session = intent.getStringExtra("session");
        if (DirectPairingService.CONNECT_PORT.equals(action)) {
            CharSequence portSeq = results == null ? null : results.getCharSequence(DirectPairingService.PORT);
            String portStr = portSeq != null ? portSeq.toString() : intent.getStringExtra(DirectPairingService.PORT_EXTRA);
            Intent forward = new Intent(context, DirectPairingService.class)
                    .setAction(DirectPairingService.CONNECT_PORT)
                    .putExtra("session", session)
                    .putExtra(DirectPairingService.PORT_EXTRA, portStr == null ? "" : portStr);
            try {
                context.startForegroundService(forward);
            } catch (RuntimeException error) {
                try { context.startService(forward); } catch (RuntimeException ignored) { }
            }
            return;
        }
        CharSequence code = results == null ? null : results.getCharSequence(DirectPairingService.CODE);
        String codeStr = code != null ? code.toString() : intent.getStringExtra(DirectPairingService.CODE_EXTRA);
        Intent forward = new Intent(context, DirectPairingService.class)
                .setAction(DirectPairingService.REPLY)
                .putExtra("session", session)
                .putExtra(DirectPairingService.CODE_EXTRA, codeStr == null ? "" : codeStr);
        try {
            context.startForegroundService(forward);
        } catch (RuntimeException error) {
            try { context.startService(forward); } catch (RuntimeException ignored) { }
        }
    }
}
