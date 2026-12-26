#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Run the actual production matcher with the macOS Foundation ICU implementation.
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s=Path("Shared/OTPBridge.swift").read_text()
s=s[:s.index('    static var directory: URL?')].replace('import AuthenticationServices','')
Path(sys.argv[1]).write_text(s+'}\n')
PY
cat >> "$work/main.swift" <<'SWIFT'
let fixtures: [(String,String?)] = [
    ("کد پیگیری: ۷۶۵۴۳۲\nرمز پویا: ۰۱ ۲۳ ۴۵\nمبلغ: ۵۰۰۰۰ ریال","012345"),
    ("رمز دوم کارت: 551029","551029"),
    ("کد ورود: ٠ ١ ٢ ٣ ٤ ٥","012345"),
    ("OTP: A7K9M2","A7K9M2"),
    ("One-time code: 12-34-56","123456"),
    ("📩 Your verification code: 9876","9876"),
    ("Login\n@site.example #012345","012345"),
    ("کد تخفیف 123456",nil),
    ("شماره سفارش: 123456",nil),
    ("Tracking code: 123456",nil),
    ("OTP: 123456789012",nil)
]
for (index,pair) in fixtures.enumerated() {
    let code = SMSVerificationCodeExtractor.preferred(body: pair.0, hint: "765432")
    precondition(code == pair.1, "OTP fixture \(index) failed")
}
precondition(OTPBridge.key("delivery:a") != OTPBridge.key("delivery:b"))
precondition(OTPBridge.domain("@site.example #123456", code: "123456") == "site.example")
precondition(OTPBridge.domain("@site.example #123456", code: "123450") == nil)
print("OTP smoke checks passed")
SWIFT
xcrun swift "$work/main.swift"
