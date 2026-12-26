# iTamas verification codes

The iOS 18+ credential provider is embedded in the iPhone app as iTamasAutoFill.appex. The host app still targets iOS 16.3. Both iOS archive workflows run scripts/test-otp.sh on macOS before building.

## Signing and activation

- Register the host and its child identifier com.itamas.autofill under the same team. If the host bundle identifier changes, adjust the extension prefix too.
- Enable AutoFill Credential Provider for both identifiers and regenerate their provisioning profiles. Use a registered App Group in AIRSIM_WIDGET_APP_GROUP for the host and all sharing extensions. The existing group.com.example.airsim.widgets value is a placeholder.
- The GitHub archive is unsigned. Preserve the embedded extension and the application-groups and autofill-credential-provider entitlements when signing. A sideload tool that removes extensions or strips either capability cannot provide this integration.
- In Settings → General → AutoFill & Passwords, enable AutoFill and iTamas. Reopen iTamas once. Clipboard copying is independent and can be turned off in iTamas.
- Focus an OTP field. iOS controls inline suggestions. A final line such as @shop.example #012345 associates an SMS with its domain. For an SMS without a domain use the iTamas code list in AutoFill. Check the recipient service before selecting a code.

## Behavior and checks

Only an unexpired completion callback from the iTamas credential provider creates a read receipt. There is no confirmation of successful sign-in. Native Messages, other providers and clipboard paste cannot generate this receipt. The host consumes the receipt when running or when it resumes and finds the matching message. Notification expansion retains the existing separate read action.

The temporary App Group records use complete file protection and are excluded from backup. They contain a sender label, token, date, optional domain and a hash of the source-scoped message ID. The code is never placed in the system identity label. The five-minute window is enforced on selection. Expired files are purged during subsequent reads or maintenance. With the phone locked, protected files may be unavailable until the app resynchronizes after unlock.

1. With Auto-Copy off, receive two messages with identical codes and distinct delivery IDs. Choose only the older one. Check the other stays unread and repeat with two Android sources.
2. Open and cancel the picker. Verify no badge change. Wait five minutes and try to select the stale row. It must not be sent.
3. Verify an inline suggestion in a matching domain field. Check that the domain-bound entry is excluded on another domain.
4. Repeat while the app is suspended and after a delayed encrypted SMS sync. Check the inbox and badge on resume. Verify that copying from an unrelated clipboard item does not mark a message read.
5. Check on a signed physical device that the extension appears in Settings and that incoming calls, Live Activity and SMS Reply still work.
