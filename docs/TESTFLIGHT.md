# TestFlight

The `TestFlight` workflow (`.github/workflows/testflight.yml`) archives a signed Release build and uploads it to
App Store Connect. It runs on a tag `ios-v*` or by hand (Actions → TestFlight → Run workflow).

Signing is cloud-managed: Xcode creates the Apple Distribution certificate and the App Store provisioning profiles
itself, with an App Store Connect API key. Nothing to export from a Mac, no `.p12` in secrets.

## Once, in the Apple Developer account

1. **Apple Developer Program** membership (developer.apple.com/programs). Note the **Team ID** on the Membership page.
2. **App IDs** (Certificates, Identifiers & Profiles → Identifiers), explicit:
   - `org.cordice.app` with the capabilities **Push Notifications** (and, inside it, **Communication
     Notifications**) and **Associated Domains**;
   - `org.cordice.app.notifications` (the Notification Service extension), no capabilities.
3. **APNs key** (Keys → +, Apple Push Notifications service). Download the `.p8` once; it goes to the server
   (`CORDICE_APNS_KEY_FILE` or `CORDICE_APNS_KEY_P8`, `CORDICE_APNS_KEY_ID`, `CORDICE_APNS_TEAM_ID`,
   `CORDICE_APNS_TOPIC=org.cordice.app`), never to this
   repository. The same key serves VoIP pushes (topic `org.cordice.app.voip`).
4. **App Store Connect → Apps → +**: platform iOS, bundle id `org.cordice.app`, SKU `cordice-ios`, primary language
   Russian.
5. **App Store Connect → Users and Access → Integrations → App Store Connect API → Team Keys → +**, access **Admin**
   (cloud signing needs it). Download `AuthKey_<KEY_ID>.p8` once; note the **Key ID** and the **Issuer ID**.

## Repository secrets

Settings → Secrets and variables → Actions → New repository secret:

| Secret | Value |
|---|---|
| `APPLE_TEAM_ID` | Team ID |
| `ASC_KEY_ID` | Key ID of the API key |
| `ASC_ISSUER_ID` | Issuer ID |
| `ASC_KEY_P8_BASE64` | `base64 -i AuthKey_<KEY_ID>.p8` (macOS) or `[Convert]::ToBase64String([IO.File]::ReadAllBytes("AuthKey_<KEY_ID>.p8"))` (PowerShell) |

## Each build

- `MARKETING_VERSION` in `Config/Base.xcconfig` is the version users see; the build number is 3000 + the run number
  (or the `build` input), so every upload gets a new one.
- Run the workflow; the build shows up in App Store Connect → TestFlight after Apple processes it (5–30 minutes).
- Export compliance: `ITSAppUsesNonExemptEncryption` is `true` in Info.plist (end-to-end encryption). App Store Connect
  asks once about the encryption; the app uses standard algorithms (AES-GCM, ChaCha20-Poly1305, X25519, ML-KEM, ML-DSA)
  for its own messages, which needs the annual self-classification report to BIS rather than a CCATS.
- External testers need Beta App Review: fill in Test Information (feedback e-mail, privacy policy URL, a sign-in for
  the reviewer).

## App Privacy (App Store Connect → App Privacy)

What the app keeps on the server and links to the account: phone number or e-mail (sign-in), name and username,
profile photo, contacts only if the user shares them, user ID, device ID (push tokens). Messages of encrypted chats
and their attachments are not readable by the server. No tracking, no third-party advertising or analytics SDKs.
The privacy manifests (`Cordice/PrivacyInfo.xcprivacy`, `CordiceKit/PrivacyInfo.xcprivacy`,
`NotificationService/PrivacyInfo.xcprivacy`) list the required-reason APIs.
