# iOS and macOS

Rules for Apple-platform apps. `any-tech.md` applies too. Splitting an app into modules, and which modules each target links, is in `apple-modules.md`.

## Project

- **Generate the Xcode project (XcodeGen or Tuist); don't commit `.xcodeproj`.** A generated project has no merge conflicts and is readable in review. Pin the generator's version in CI.
- **Pin the Xcode version in CI**, and note any difference from the local version. A runner image that moves to a new Xcode changes the SDK and the compiler under you, and a build breaks or behaves differently with no change in the repo.
- **Set the deployment target explicitly.** A default that moves with the Xcode version changes who can install the app without anyone deciding it.
- **Use Swift strict concurrency from the first commit.** Adopting it later costs more.
- **Decide sandboxing and entitlements at the start.** They constrain the design.
- **Scan for dead code on a Release build, and wrap preview-only helpers in `#if DEBUG`.** A Debug build compiles helpers that only `#Preview` blocks use, and Periphery can't see the previews, so it reports the helpers as unused. In Release they aren't compiled, so they drop out of the scan, and anything left that nothing uses is real dead code. `any-tech.md` (Dead code) has the tool and the template.

## Warnings

`any-tech.md` (Warnings) has the rule; these are the Apple parts.

- **Read compiler warnings from xcodebuild's own output, and runtime warnings from the result bundle.** xcbeautify and similar formatters drop lines, so tee xcodebuild's output to a file first. Count `warning:` lines whose path is in the repo and not under the build folder, where Swift packages are checked out: `path:line:column: warning:` from the compilers, and `path: warning:` for a warning about a whole file, such as an asset catalog's, an Info.plist's or the project's. Lines with no path, such as `ld: warning:` or a build phase's, may be the repo's or a package's, so a repo that can tell them apart counts them too; otherwise read them in the log when the check passes. The build tool prints a whole file's warning only when it processes that file again, so the files to compile again on the next run (`any-tech.md`, Warnings) include the files inside a listed folder, such as an asset catalog's. Pass `-resultBundlePath` to each test action, then list the tests with `xcrun xcresulttool get test-results tests` and read nodes whose `nodeType` is `Runtime Warning`. A test with more than one shows a single node named "Multiple Runtime Warnings" there: read that test's warnings, with their file and line, from `xcrun xcresulttool get test-results test-details --test-id`. Runtime warnings cover SwiftUI's misuse warnings, the Thread Performance Checker and issues a test records as warnings; a passing run doesn't print them.
- **`SWIFT_TREAT_WARNINGS_AS_ERRORS` and `GCC_TREAT_WARNINGS_AS_ERRORS` fail at compile time, before any test runs.** Use them when that is what you want, such as in a release build. They don't catch runtime warnings, and they stop at the first file that warns, so the check after the tests above is the default. Swift 6.1 and later control warnings by diagnostic group (SE-0443): `-Werror <group>` and `-Wwarning <group>`, applied left to right with the last one winning, which Xcode exposes as `SWIFT_WARNINGS_AS_ERRORS_GROUPS` and `SWIFT_WARNINGS_AS_WARNINGS_GROUPS`. A warning's group is the name in square brackets after it, such as `[#ActorIsolatedCall]`. A Swift package sets the same with `.treatAllWarnings(as: .error)` and `.treatWarning("Group", as: .warning)` in its target's `swiftSettings` (Swift 6.2, SE-0480). These apply only to the package's own targets, never to a remote dependency, whose warnings SwiftPM suppresses.
- **Declare a `Sendable` conformance in the type's own file, including one a protocol implies.** Swift rejects a retroactive `Sendable` conformance in another file, as an error in a later language mode, and a protocol that refines `Sendable` counts as one. Put the extension that adopts such a protocol beside the type, or use `@unchecked Sendable` only for a type you don't own.
- **Isolate a test helper that uses UIKit or AppKit to the main actor.** A class that makes windows or views without `@MainActor` reaches main-actor API from a nonisolated context, which strict concurrency reports at every call. Put `@MainActor` on the helper, not only on the suite that uses it.
- **Render a view in tests; don't read its `body`.** A test that reads `.body` runs it outside any view, where its `@State` and `@Environment` aren't installed: SwiftUI records "Accessing State's value outside of being installed on a View" for each, and the body reads defaults that the app never would. Put it in a `UIHostingController` (`NSHostingController` on macOS) in a window and lay it out, or use `ImageRenderer`.
- **Match the QoS of whoever waits.** The Thread Performance Checker reports a thread waiting on one at a lower quality of service. Apple's guidance: don't block on `DispatchSemaphore.wait` or `DispatchGroup.wait` to make asynchronous work synchronous, keep a waiting thread's QoS the same as or lower than the thread that signals it, and give each queue or task an explicit QoS. A database or connection pool shared by the main thread and background work, such as GRDB's `DatabasePool`, hands connections back at the caller's priority, so a `.utility` or default-priority caller can hold up a main-thread read: call it from tasks at the pool's own QoS (GRDB's is `.userInitiated`), in the app and in its tests.

## Identity and signing

- **Decide the bundle ID, team and signing identity before the first build that reaches a user.** Changing them later causes keychain prompts, breaks updates and resets permissions.
- **Sign and notarize from the first release.** An unsigned build can't be opened by a normal user.
- **Set `ITSAppUsesNonExemptEncryption = NO`** when the app uses no encryption beyond Apple's, or TestFlight holds its builds.

## Release

- **Verify the shipped artifact in the release job.** Run `codesign --verify`, `stapler validate` and `spctl --assess` on each archive and disk image, and fail the release if any fails. A signing or notarization fault otherwise shows up only when a user's Mac refuses to open the app.
- **Distribute macOS apps as a disk image with a drag-to-Applications window**, plus a zip for the updater. The disk image shows a first-time user where the app goes, so it isn't run from Downloads; updaters such as Sparkle install most reliably from a zip.

## Forced updates

`any-tech.md` (Forced updates) has the rule; these are the Apple parts.

- **An app compares against `CFBundleShortVersionString`, and sets the minimum per platform.** It is the version users see and it only goes up, so compare it part by part. `CFBundleVersion`, the build number, only has to be unique within one version, so compare it only if the repo keeps it rising across every version, such as from the CI run number. Send both with the platform: the build number tells two builds of one version apart. An iOS app and its Mac version can ship on different schedules, so one minimum for both would lock out one of them or neither.
- **Point the update button at the build's own install source.** An App Store build opens its App Store page, a macOS build with Sparkle starts Sparkle's update check, and a TestFlight build sends the user to TestFlight.
- **An SDK sends its own version, set as a constant at release, never `CFBundleShortVersionString` or `CFBundleVersion`.** Read at run time inside someone else's app, those keys give the host app's version, and a Swift package has no bundle version of its own. Set the constant in the release pull request, and have the release job create the tag from it, failing if that tag already exists: a Swift package's users build the source at the tag, so a value the release job writes after tagging never reaches them. Send that version with the SDK's name and the platform (`any-tech.md`, Forced updates). An app of yours that embeds the SDK still sends its own bundle version for its own check.
- **Put the version check in a services module, behind a protocol, with the screen in shared UI.** The app, and any extension or widget that calls the API, reach it from one place, and tests and previews use a fake (`apple-modules.md`). An extension or widget can't show a blocking screen, so it shows the "update the app" state instead.

## Platform services

- **Put the keychain, notifications, launch-at-login and similar services behind protocols.** Tests must not write to the real keychain, post real notifications or register login items, least of all on a shared machine.
