# Dependency upgrade - 2026-11-16

## Toolchain and packages

- Flutter 3.50.0 stable / Dart 3.14.0; SDK requirements declared in pubspec.yaml.
- Java 27; Android Gradle Plugin 9.5.1; Gradle 9.9.1.
- Kotlin is provided by AGP's built-in support; Google Services plugin 4.6.0; desugar_jdk_libs 2.1.5.
- Android compile/target SDK 37; NDK 30.0.15729638 shared across Android modules.
- Android Java/Kotlin bytecode targets 17 while the Gradle runtime uses Java 27.
- iOS deployment target 15; macOS deployment target 12, matching updated native plugins.
- All direct runtime packages use their latest stable published versions at migration time.
- Material UI moved from deprecated Flutter imports to material_ui 1.11.0.
- Google Sign-In uses the version 7 singleton/initialization/authentication API.
- Full resolved versions are checked into pubspec.lock.

## Compatibility limits

- Hive 2.2.3 / hive_flutter 1.1.0 / hive_generator 2.0.1 are still their latest stable releases.
  Hive's generator constrains analyzer/build_runner. The resolver selects build_runner 2.4.13;
  forcing 2.17.1 would require replacing the existing generator/storage ecosystem.
  Code generation is restricted to the two Hive models in build.yaml and was verified.
- Some transitive dependencies are pinned by Flutter or other packages. No dependency_overrides
  are used to bypass compatibility checks.
- Android enables built-in Kotlin and the new AGP DSL. The external Kotlin plugin and legacy
  BaseExtension configuration are removed. Java/Kotlin bytecode remains targeted at Java 17.
- Firebase Messaging uses register/onRegistered with installation IDs (FID), not getToken.
  Deploy the updated backend BEFORE distributing this APK. The registration endpoint now
  accepts {"token":"<FID>","installationId":true}; omitted/false still means a legacy token.
  The backend sends FIDs using message.fid and old clients using message.token.
  Existing rows receive installation_id=false via the JPA column default. No schema.sql
  migration or deletion of existing push registrations is needed with Hibernate schema update.
- The latest installed firebase_messaging 17.1.0 still compiles deprecated compatibility
  code internally: BaseBundle.get, FirebaseMessaging.deleteToken/getToken and onNewToken.
  These four upstream Java warnings are visible with -Xlint:deprecation; app code no longer
  calls these APIs. The shared Pub cache is not patched and warnings are not suppressed.

## Existing installations

### Android environment assets

Flutter 3.50.0 can omit dotfiles from Android APK assets even when Flutter's intermediate
asset directory contains them. The application now bundles `config.env` instead of `.env`,
following the [documented workaround](https://github.com/java-james/flutter_dotenv#android-flutter-3500).
Copy an existing frontend `.env` to `config.env`, or use `config.env.example` for a new checkout.
The backend's `.env` is unrelated and must not be copied into the app. These assets are public
client configuration, not a place for secrets. CI creates an empty `config.env` for tests.
An absent or empty runtime environment asset no longer aborts app startup; Google Sign-In
still needs its appropriate client configuration. Fully restart/reinstall the rebuilt app
after changing asset names; hot reload does not update the installed Android asset package.

Secure Storage 11 removed legacy Android ciphers used before version 10.
Users updating directly from this app's previous Secure Storage 9 version may need to sign in again.
Preserving their existing login requires a separately distributed version 10 bridge release
that reads/migrates their storage before version 11 is installed; merely installing version 10
on the developer machine does not migrate end-user devices.
Hive user data and pending offline actions retain their existing formats and storage keys.
Test upgrades on a device with existing data, including offline actions, before distribution.

## Verification

Run flutter analyze, flutter test, and flutter build apk --release with the new SDK.
The migration verifies installation registration success, native failure, stream failure,
timeout/listener cleanup, backend persistence, legacy compatibility and both FCM target fields.
Verified: Flutter analysis reports no issues, all 84 frontend tests pass, and the release
APK builds successfully with built-in Kotlin and the new DSL enabled.
Release signing still uses the existing debug key; configure a production signing key before
publishing. Push delivery must also be checked on a physical device against the updated backend.
iOS builds require macOS/Xcode; real Google login, push delivery, and storage upgrade behavior
need device tests and are not established by widget/unit tests alone.
Windows desktop compilation is not verified: flutter doctor reports missing Visual Studio
C++/CMake/Windows SDK components on this machine.

## Patch upgrade - 2026-11-29

- Flutter 3.50.1 and Dart 3.14.0, including the CI pin.
- Android Gradle Plugin 9.5.3, Gradle 9.9.3 and NDK r30 (30.0.16248370).
- Material UI 1.11.1 and Flutter Local Notifications 23.0.4, plus compatible
  transitive releases recorded in the lockfile.
- The existing Hive records and generated adapters still use the same formats.
- The Android release build uses the configured debug signing key. Distribution
  through the Play Store requires the production signing configuration.
