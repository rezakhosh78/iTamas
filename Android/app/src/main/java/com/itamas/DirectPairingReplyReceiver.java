package com.itamas;

import android.app.RemoteInput;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Bundle;

/** Receives inline notification RemoteInput reliably on Android 11-15 OEMs and forwards to DirectPairingService. */
public final class DirectPairingReplyReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (context == null || intent == null) return;
        Bundle results = RemoteInput.getResultsFromIntent(intent);
        CharSequence code = results == null ? null : results.getCharSequence(DirectPairingService.CODE);
        String codeStr = code != null ? code.toString() : intent.getStringExtra(DirectPairingService.CODE_EXTRA);
        String session = intent.getStringExtra("session");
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
