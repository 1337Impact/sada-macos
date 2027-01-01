# Code signing

Without extra setup, `./scripts/build_app.sh` produces an ad-hoc signed app. That works, but macOS may ask for Microphone and Accessibility permissions again after every rebuild because the app's identity changes.

To keep permissions across rebuilds, sign with your own Apple certificate. Create the git-ignored file `scripts/signing.local.env` with your own values.

```bash
SIGNING_IDENTITY="Apple Development: Your Name (ABCDE12345)"
SIGNING_TEAM="ABCDE12345"
# Optional: override the default bundle ID from scripts/config.env
BUNDLE_ID="com.example.sada"
```

List your identities with `security find-identity -v -p codesigning`. When `SIGNING_IDENTITY` is set, the build fails instead of falling back to ad-hoc signing if the identity is missing, and it verifies the signed bundle before replacing `Sada.app`. Run `python3 scripts/generate_xcode_project.py` after changing signing settings. Compare builds with `codesign -d -r- Sada.app`.
