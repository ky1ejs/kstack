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

`any-tech.md` (Warnings) has the rule; these are the Apple parts. `checks/check-apple-warnings.sh` does the counting: copy it, and run it last in the test script.

- **Read compiler warnings from xcodebuild's own output, not a formatter's.** xcbeautify and similar tools drop lines, so save the output with `tee` before the formatter, and leave `-quiet` off: a clean quiet build prints nothing, which looks the same as a log that wasn't saved. Count the lines that start with a path in the repo: `path:line:column: warning:` from the compilers, and `path: warning:` for a whole file, such as an asset catalog, an Info.plist or the project. Leave out the derived data folder when it is inside the repo, because Swift packages are checked out there.
- **Read runtime warnings from the result bundle; a passing run doesn't print them.** They cover SwiftUI's misuse warnings and the Thread Performance Checker. Pass `-resultBundlePath` to each test action, then read the `Runtime Warning` nodes in `xcrun xcresulttool get test-results tests --path <bundle>`. A test with several shows one node there, named "Multiple Runtime Warnings", so read that test's own from `xcrun xcresulttool get test-results test-details --path <bundle> --test-id <id>`.
- **Touch each file that warned, so the next build compiles it again.** Xcode doesn't repeat the warnings of a file it doesn't compile. For a warning on a folder, such as an asset catalog, touch the files inside it.
- **Keep the compiler's own warnings-as-errors settings for what the check can't do,** such as stopping one kind of warning in a Release build. `SWIFT_TREAT_WARNINGS_AS_ERRORS` and `GCC_TREAT_WARNINGS_AS_ERRORS` fail the build before any test runs, and never see runtime warnings. To pick out one kind, use its diagnostic group (Swift 6.1, SE-0443), the name in brackets after the warning, such as `[#ActorIsolatedCall]`:
  - **One group as errors:** `SWIFT_WARNINGS_AS_ERRORS_GROUPS`.
  - **Everything but one group as errors:** `OTHER_SWIFT_FLAGS = $(inherited) -warnings-as-errors -Wwarning <group>`. `SWIFT_WARNINGS_AS_WARNINGS_GROUPS` beside `SWIFT_TREAT_WARNINGS_AS_ERRORS` doesn't do it: the last flag wins, and Xcode puts the flag for all warnings last.
  - **A Swift package:** `.treatAllWarnings(as: .error)`, then `.treatWarning("<group>", as: .warning)`, in each target's `swiftSettings` (Swift 6.2, SE-0480). SwiftPM drops these from remote dependencies and suppresses their warnings.
- **Declare a `Sendable` conformance in the type's own file, including one a protocol implies.** The compiler warns about one declared in another file, and makes it an error in a later language mode. So the extension that adopts a protocol which refines `Sendable` goes beside the type. Use `@unchecked Sendable` elsewhere only for a type you don't own and know to be safe.
- **Put `@MainActor` on a test helper that uses UIKit or AppKit.** Put it on the helper itself: the attribute on a suite doesn't reach a type declared beside it, and strict concurrency then warns at each call the helper makes.
- **Render a view in tests; don't read its `body`.** Read outside a view, `body` has no `@State` or `@Environment` installed. SwiftUI records a warning for each, and the test checks default values, not the ones the app shows. Put the view in a `UIHostingController` (`NSHostingController` on macOS) in a window and lay it out, or use `ImageRenderer`.
- **A thread that waits on another needs the same quality of service or lower.** Otherwise the Thread Performance Checker reports a priority inversion. Apple's "Diagnosing performance issues early" says not to use a semaphore or a dispatch group to make asynchronous work synchronous, and to give each queue you create an explicit quality of service. With a library that runs its own queues, call it at their level: GRDB's database queues default to `.userInitiated`, so a task at a lower priority that shares a pool with the main thread can make the main thread wait.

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
