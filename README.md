# cafe_cashier

A new Flutter project.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Lab: Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Cookbook: Useful Flutter samples](https://docs.flutter.dev/cookbook)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## Build variants
- Public update build (what is on GitHub Releases): `assets/cafe.db` is an empty placeholder, no Supabase key.
  `flutter build apk --release --target-platform android-arm64 --dart-define=UPDATE_REPO=mghonem2500-tech/9rwq4z76qdts`
  It only updates an existing install, or starts empty and downloads data from Supabase on first run.
- Private full build (fresh install with seed): put the seed db at `assets/cafe.db` and add `--dart-define=SUPABASE_KEY=<publishable key>`.
- Signing: the app is signed with the owner's key, which is never in this repo. A build made from this repo with another key will not install over the owner's phone.

## Publishing an update (GitHub Releases)
1. Raise `version:` in pubspec.yaml (e.g. 1.0.22+22) and `kBuildNumber` in lib/updater.dart to the same number.
2. Build the public APK signed with the owner's key.
3. GitHub > Releases > Draft a new release. Tag: `v22` (v + build number). Attach exactly one file ending in `.apk`. Publish (not draft, not pre-release).
The app compares the number in the tag with its own build number.
