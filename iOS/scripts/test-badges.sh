#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
{
  echo 'import Foundation'
  sed -n '/^    static func conversationKey(/,/^    static func publishBadgeSnapshot(/{ /static func publishBadgeSnapshot(/!p; }' Shared/IPhoneSMSNotificationSound.swift
  cat <<'SWIFT'
let phone = "09121234567"
var counts = [badgeKey(sender: phone, agentID: "a"): 2,
              badgeKey(sender: phone, agentID: "b"): 3,
              badgeKey(sender: phone, agentID: nil): 1,
              badgeKey(sender: "bank", agentID: "a"): 1]
func take(_ sender: String, _ agent: String?) -> Int {
    consumeSenderCount(sender: sender, agentID: agent, counts: &counts)
}
precondition(take("", nil) == 0)
precondition(take("spam", "a") == 0)
precondition(take("+989121234567", "a") == 3)
precondition(take(phone, "a") == 0)
precondition(take("00989121234567", nil) == 3)
precondition(take("BANK", "a") == 1 && counts.isEmpty)
print("Badge attribution passed")
SWIFT
} | sed 's/^    static func /func /' > "$work/main.swift"
swift "$work/main.swift"
