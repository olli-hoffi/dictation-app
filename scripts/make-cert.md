# One-time: create the self-signed code-signing certificate

Dictation OS is signed with a self-signed certificate so its macOS permissions (Microphone,
Input Monitoring, Accessibility) stick across rebuilds. TCC ties a granted permission to the
signing identity plus the bundle id. Ad-hoc signing (`codesign -s -`) changes the identity on every
build, so the grants would drop every time. A stable self-signed identity fixes that.

You only do this once. The certificate lives in your login keychain and never leaves the machine.

Identity name used everywhere: **`dictation-dev`** (build-app.sh signs with exactly this name).

## Create it with Keychain Access (the reliable path)

1. Open **Keychain Access** (Spotlight -> "Keychain Access").
2. Menu bar: **Keychain Access -> Certificate Assistant -> Create a Certificate...**
3. Fill in:
   - **Name:** `dictation-dev`
   - **Identity Type:** Self-Signed Root
   - **Certificate Type:** **Code Signing**
   - Tick **Let me override defaults** (so we can widen the validity period).
4. Click **Continue**. On "Certificate Information", bump **Validity Period** to something long
   (e.g. `3650` days) so you are not regenerating it yearly. Continue.
5. Keep clicking **Continue** through the remaining panes (defaults are fine). On the keychain
   pane, make sure it targets the **login** keychain. Click **Create**, then **Done**.

## Verify from the terminal

```sh
security find-identity -v -p codesigning
```

You should see a line containing `dictation-dev`. That is the identity `build-app.sh` looks for.

If codesign later complains it cannot find the identity or that it is untrusted:
- In Keychain Access, find the `dictation-dev` certificate, double-click it, expand **Trust**, and
  set **Code Signing** to **Always Trust**. Close (you will be asked for your login password).

## Why not a CLI-only path
`openssl` + `security import` can produce a code-signing cert too, but getting the key usage,
extended key usage and trust settings right so `codesign` accepts it is fiddly and easy to get
subtly wrong. The Certificate Assistant sets all of that correctly in a couple of clicks, and this
is a one-time step, so the GUI path wins.
