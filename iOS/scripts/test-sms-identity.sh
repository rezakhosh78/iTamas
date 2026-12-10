#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-sms-tests.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
source = (root/'iTamas/APIModels.swift').read_text()
models = source[source.index('struct CallRecord:'):source.index('struct CallStatus:')]
models += source[source.index('enum SMSDirection:'):source.index('struct SMSStatus:')]
prefs = (root/'iTamas/ConnectionModePreference.swift').read_text()
models += prefs[prefs.index('enum AndroidAgentBindingPreference'):prefs.index('struct ConnectionModeRuntimePolicy')]
(out/'Models.swift').write_text('import Foundation\nimport CryptoKit\n' + models)
PY
xcrun swiftc "$OUT/Models.swift" "$ROOT/iTamas/LocalHistoryStore.swift" "$ROOT/Shared/WatchCallPayload.swift" "$ROOT/SMSIdentitySmoke/main.swift" -o "$OUT/checks"
"$OUT/checks"
