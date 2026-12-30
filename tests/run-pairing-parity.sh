#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
base=Android/app/src/main/java/com/itamas/voble
# Desktop-only X25519 adapter. Keep Android's transcript and key schedule intact.
cat >"$tmp/PairingCrypto.java" <<'JAVA'
package com.itamas;
import java.security.*;
import java.util.HexFormat;
import java.security.spec.*;
import javax.crypto.KeyAgreement;
public class PairingCrypto {
 public static class KeyMaterial { public byte[] privateRaw,publicRaw; }
 public static KeyMaterial generateKeyMaterial(){throw new UnsupportedOperationException();}
 public static byte[] sharedSecret(byte[] secret,byte[] peer) throws GeneralSecurityException {
  var hex=HexFormat.of();
  var factory=KeyFactory.getInstance("X25519");
  var ka=KeyAgreement.getInstance("X25519");
  ka.init(factory.generatePrivate(new PKCS8EncodedKeySpec(hex.parseHex("302e020100300506032b656e04220420"+hex.formatHex(secret)))));
  ka.doPhase(factory.generatePublic(new X509EncodedKeySpec(hex.parseHex("302a300506032b656e032100"+hex.formatHex(peer)))),true);
  return ka.generateSecret();
 }
}
JAVA
cat >"$tmp/Parity.java" <<'JAVA'
import com.itamas.voble.VoBLEPairingManager;
import java.nio.file.*;
import java.util.*;
public class Parity {
 public static void main(String[] args) throws Exception {
  byte[] a=new byte[32],b=new byte[32],n=new byte[32],m=new byte[32];
  for(int i=0;i<32;i++){a[i]=(byte)(i+1);b[i]=(byte)(i+33);}
  Arrays.fill(n,(byte)17); Arrays.fill(m,(byte)34);
  var t=new VoBLEPairingManager.Transcript("samsung-test",VoBLEPairingManager.publicKey(a),VoBLEPairingManager.publicKey(b),n,m);
  var result=VoBLEPairingManager.derivePairing(a,t.iphonePublicKey(),t);
  var hex=HexFormat.of();
  String tests=Files.readString(Path.of("iOS/iTamasTests/iTamasTests.swift"));
  String fixture=tests.substring(tests.indexOf("func testVoBLEPairingTranscriptAndSessionKeysAreDeterministic"),tests.indexOf("func testVoBLEReplayWindowRejectsDuplicateExpiredAndRevokedPeer"));
  for(String value:List.of(hex.formatHex(result.pairingKey()),result.sas(),hex.formatHex(VoBLEPairingManager.reconnectTag(result.pairingKey(),t))))
   if(!fixture.contains("\""+value+"\"")) throw new AssertionError("Swift fixture mismatch");
  System.out.println("PASS Android pairing, SAS and reconnect match Swift fixtures");
 }
}
JAVA
javac -d "$tmp" "$tmp"/*.java "$base"/VoBLEPairingManager.java "$base"/VoBLEProtocol.java "$base"/VoBLECredentialStore.java "$base"/VoBLEReplayWindow.java
java -cp "$tmp" Parity
python3 - <<'PY'
from pathlib import Path
import hmac,re
java=Path('Android/app/src/main/java/com/itamas')
swift=Path('iOS/iTamas')
def compare(android,ios,pattern):
    left=re.search(pattern,(java/android).read_text())[1]
    right=re.search(pattern,(swift/ios).read_text())[1]
    if left!=right: raise SystemExit(f'Protocol mismatch: {android} vs {ios}')
    return left
compare('PairingCrypto.java','SamsungPairingCrypto.swift',r'"(\w+Pair/v1:)')
compare('voble/VoBLEPairingManager.java','VoBLEPairing.swift',r'"(\w+/VoBLE/v1/)"')
compare('voble/VoBLEPairingManager.java','VoBLECentralController.swift',r'"(\w+/VoBLE/v1/qr/)')
compare('bridge/BridgeProtocol.java','AudioSessionController.swift',r'"(\w+READY)"')
prefix=compare('voble/VoBLEMediaSession.java','VoBLEMediaTransport.swift',r'"([a-z]+-early-media-v1:)"')
msg=(prefix+'11111111-1111-4111-8111-111111111111').encode()
expected=hmac.digest(bytes([7])*32,msg,'sha256').hex()
if expected not in Path('iOS/iTamasTests/iTamasTests.swift').read_text(): raise SystemExit('Early media fixture mismatch')
print('PASS pairing prefixes, QR, audio acknowledgement and early media fixture')
PY
