# Android in-app updates

The Android app checks the public GitHub Releases API when it starts and has an update icon in the app bar. When a newer signed release exists, **Update now** downloads the APK inside SmartExtract and opens Android's installer. Android still asks the device owner to approve the installation. The app verifies the package name and signing certificate before opening the installer; a mismatched signature is stopped so the existing app and its data are not replaced.

## One-time release signing setup

A stable signing key is required. Never commit the keystore or passwords to this public repository.

From the repository root in PowerShell, create a release key (choose and keep a strong password):

```powershell
keytool -genkeypair -v -keystore .\mobile_app\android\app\release-key.jks -keyalg RSA -keysize 2048 -validity 10000 -alias smartextract-release
```

Copy the encoded keystore to the clipboard:

```powershell
$releaseKeystoreBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes("$PWD\mobile_app\android\app\release-key.jks"))
Set-Clipboard $releaseKeystoreBase64
Remove-Variable releaseKeystoreBase64
```

In GitHub, open **Settings → Secrets and variables → Actions → New repository secret** and add:

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | Clipboard content from the command above |
| `ANDROID_STORE_PASSWORD` | Keystore password |
| `ANDROID_KEY_ALIAS` | `smartextract-release` |
| `ANDROID_KEY_PASSWORD` | Key password |

Once all four secrets exist, every push to `main` builds a signed APK and publishes a release that the app's update checker can install.

## Google sign-in fingerprint

A new release signing certificate has a SHA-1 fingerprint. The GitHub Actions release job prints it as `Release signing SHA-1`. Add that fingerprint to the Android OAuth client in the same Google Cloud project used by SmartExtract, with package name:

`com.smartextract.smart_extract_ai`

The build's web/server OAuth client ID is already supplied by the workflow. The Android OAuth package and SHA-1 must match the installed APK's signer.

## First release transition

An APK currently installed with a GitHub runner's temporary debug key cannot be replaced by the new stable release key. Android blocks updates across different signatures. Back up SmartExtract data, install the first stable signed release once, then restore the backup. After that one-time migration, future releases use the same key and the in-app **Update now** path can update without uninstalling.

The app asks Android to approve each installation. Android does not allow SmartExtract to silently install an APK downloaded outside Google Play.
