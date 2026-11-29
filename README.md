# Docsy

An offline Android document workspace built with Flutter and Rustina Office's Rust engines. Persian and English, RTL/LTR, light and dark themes, with a bundled Vazirmatn font. The library starts empty; documents are selected or created by the user.

## What works

| Document | Offline viewing | Editing | Export |
|---|---|---|---|
| Word (DOCX; DOC, RTF and ODT imports) | PDF generated locally by WordCraft | Append text; find and replace | DOCX, PDF |
| Excel (XLSX; XLS and ODS imports) | Sheet selector and paged cell grid | Text, numbers and formulas in cells | XLSX, CSV |
| PowerPoint (PPTX) | Slide images rendered locally by DeckCraft | Edit existing text; add text boxes and slides | PPTX, PDF |
| PDF | Zoomable in-app PDF viewer | Read only | Original file |
| TXT, CSV | Text preview, up to 2 MiB | Read only | Original file |
| Legacy PPT, ODP and other unsupported formats | Handoff to an installed compatible app | External app | External app |

The Excel view displays cell values, rather than a page-layout reproduction of charts, images or merged-cell formatting. PowerPoint viewing is static; animations and embedded videos do not play. Import/export fidelity depends on the upstream engines and is not equivalent to Microsoft Office. Password entry and advanced rich-text formatting controls are not implemented.

## Files and privacy

Documents remain on the device. Imports are copied into app-private storage. Office editing uses a temporary working copy. **Save** writes an independent library document; **Export** opens Android's system save picker. Closing an unsaved workspace requires discarding its changes explicitly. Removing a library entry deletes only Docsy's managed copy, never the original import source.

Office input files are limited to 32 MiB. Native JSON requests are limited to 4 MiB. Spreadsheet pages read at most 320 cells; all columns and rows remain reachable through navigation. Slide preview images are bounded to 1600 × 1200 pixels. Native work runs outside Flutter's UI isolate; library rows and sheet rows build lazily.

## Build

- Flutter **3.44.0** (pinned in CI), Rust stable, Java 17, Android SDK 36 and an Android NDK.
- Android 10 / API 29 or newer; ARM64 and x86_64.

```sh
bash tooling/check_office_source.sh
cargo test --manifest-path native/office_bridge/Cargo.toml
cargo build --manifest-path native/office_bridge/Cargo.toml
flutter create --platforms=android --org com.sahandse --project-name docsy .
# Set compileSdk = 36 and minSdk = 29 in android/app/build.gradle.kts.
flutter pub get
mkdir -p assets
base64 --decode tooling/docsy_icon.png.base64 > assets/docsy_icon.png
dart run flutter_launcher_icons
rustup target add aarch64-linux-android x86_64-linux-android
cargo install cargo-ndk --locked
bash tooling/build_office_android.sh
flutter analyze
DOCSY_OFFICE_LIBRARY="$PWD/native/office_bridge/target/debug/libdocsy_office_bridge.so" flutter test
flutter build apk --release --target-platform android-arm64,android-x64
flutter build appbundle --release --target-platform android-arm64,android-x64
```

`ANDROID_NDK_HOME` must point to an installed NDK. The native build uses 16 KiB ELF page alignment. Upstream source is pinned to `c310c1d788603853cf22affc1b23fb10f1033239`; the existing filesystem-boundary patch is preserved.

## Validation and release status

CI runs real native Office file creation/reopening, Word replacement and PDF export, spreadsheet formula calculation, slide rendering, Dart FFI calls, and a Flutter Excel workspace create/edit/save/reopen test. Responsive widget tests cover 320, 390 and 840 pixels, both languages and themes. The Android smoke job installs and launches the APK in an emulator.

CI artifacts are **candidates**, not a declaration of store readiness. The generated Flutter scaffold uses its default development signing configuration until a stable release key is configured. Store distribution requires production signing, signature verification, successful native loading on Android, and release approval.

CI supports the optional repository secrets `DOCSY_KEYSTORE_BASE64`, `DOCSY_STORE_PASSWORD`, `DOCSY_KEY_ALIAS` and `DOCSY_KEY_PASSWORD`. All four must be present together. Without them, CI produces development-signed candidates. Downloaded candidates can also be signed locally using `tooling/sign_candidates.py` and the separately retained key backup; this verifies both signatures, compares certificates and payloads, and checks 16 KiB APK/ELF alignment. Never commit the private key or its credentials. No GitHub Release is published automatically.

## Credits

Rustina Office and the upstream WordCraft, GridCraft and DeckCraft projects provide the native engines. Their original license/credit files and bundled-font notices ship in `assets/licenses/` and are accessible from the app's license page. Vazirmatn is by the Vazirmatn Project Authors under SIL OFL 1.1; its notice is in `assets/fonts/OFL-Vazirmatn.txt`.
