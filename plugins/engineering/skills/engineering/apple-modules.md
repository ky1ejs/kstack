# iOS and macOS modules

How to split an Apple-platform app into modules, and how each target (the app, its extensions and widgets, a watch app, an App Clip, tests and previews) links only the modules it needs. `apple.md` and `any-tech.md` apply too.

## Where modules live

- **Put the modules in one local Swift package in the repo, and keep the generated project for the products.** For example `Modules/Package.swift`, with one library target and one library product per module. The XcodeGen or Tuist spec then declares only what ships or launches: the app, its extensions and widgets, a watch app, an App Clip and UI tests, each linking the package products it needs. The compiler enforces each boundary: a module sees only the modules it declares and only their public API, and SwiftPM refuses a cycle between targets. The manifest is short Swift that reads well in review and has no merge conflicts, as with the generated project (`apple.md`, Project). The package builds and tests without the project: `xcodebuild` on the scheme Xcode makes for the package, or `swift build` and `swift test` while every module builds for the machine running them. The layout is the same under either generator.
- **Use the generator's framework targets for a module only when a package target can't do the job,** such as a module that mixes Swift and Objective-C, which SwiftPM splits into two targets, or one that needs a build phase script. Record each one in a decision record. A Tuist repo that uses Tuist's own module caching may declare every module as a Tuist target instead; record that too. Two ways of declaring modules in one repo make every reader and every check look in both.
- **Keep one package until a set of modules ships somewhere else.** One manifest resolves once, and `package` access (Access control, below) reaches only within one package. Move modules to a package of their own when another repo or app uses them, and version it like any dependency.
- **Give each module its own library product.** A product that bundles several modules makes every target that wants one of them link them all.

## Splitting

- **Split into these kinds, and let dependencies point only one way: app targets, then features, then shared UI and services, then core.**
  - **Core:** models, domain logic, persistence and the API client generated from the schema (`any-tech.md`, APIs). It imports no UI framework.
  - **Services:** a module per system or network service with its protocol, such as `Keychain`, and a `<Name>Live` module with the implementation (`apple.md`, Platform services). Only targets that run the service link the live module.
  - **Shared UI:** styles, shared views and the assets they use.
  - **Features:** one module per user-facing feature, named `<Name>Feature`, holding its screens and view models.
  - **App targets** in the generated project are the composition roots. They create the live services, hand them to the features, and hold the entitlements, the `Info.plist` and the app-only resources.

  A graph whose edges all point one way can't cycle. A change rebuilds and retests only the modules above it, and each target can take a subset without pulling in the rest.
- **A feature never depends on another feature.** Moving between features goes through the app target, which builds each feature's screen and passes it closures or a route type from core. When two app targets share that wiring (an iOS and a macOS app, say), or you want to test it without the app, put it in one `<Name>Root` module the app targets link. A feature that imports another builds and tests with it, and two that import each other are a cycle. The `Feature` and `Root` suffixes let a reader, and `check-swift-modules.sh`, see the break.
- **Start with a few modules, and split one when a second target or a slow test asks for it.** A new app starts with core, the service modules it uses, shared UI, a module per feature and the app target. Split a module further when a second target, such as a widget, needs part of it and not the rest, or when its build or tests get slow enough that people avoid running them. A module per type adds a manifest entry, a test target and an access boundary to keep, for no target that wants it alone.

## Access control is the boundary

- **Leave declarations `internal`; make one `public` only when another module calls it.** Every public declaration is something other modules can depend on, so a refactor has to keep it. Internal code changes without touching any other module.
- **Use `package` for what other modules in the package need and the app's targets must not,** such as a hook a module's `<Name>Testing` module uses. The compiler enforces it, and the targets in the generated project, being outside the package, can't see it.
- **For a service, make the live type `internal` and expose a function that returns the protocol.** Callers then depend only on the protocol, so a fake stands in anywhere, and the live type changes without touching them.
- **Use `@testable import` only in a module's own test target.** Anywhere else it reaches past the boundary, and it compiles only in builds with testability on, so the code breaks in Release.
- **Keep Periphery's `retain_public: false`, and scan schemes that build every module.** A public declaration no module calls is then reported as dead code, so the public API stays the part that's used. `retain_public: true` is for a library whose callers are outside the scan (`any-tech.md`, Dead code).

## Targets that use a subset

- **Each target links only the products its job needs, listed in the generated project's spec.** An extension, widget, watch app or App Clip starts with nothing. Extensions run under tight memory limits, an App Clip under a size limit, and each module a target links adds to its size and build time and is code it can call.
- **Compile every module as extension-safe unless it wraps an API that extensions can't use.** In the package, give the target `swiftSettings: [.unsafeFlags(["-application-extension"])]`; on a generator framework target, set `APPLICATION_EXTENSION_API_ONLY: YES`. The compiler then rejects APIs an extension can't call, such as `UIApplication.shared`, anywhere in the module. Code written for the app alone tends to be wanted by a widget or a share extension later, and making it safe then means rewriting what it calls. Put app-only calls, such as opening a URL or registering background tasks, in a `<Name>Live` module only the app links, or in the app target, behind a protocol the features use. SwiftPM refuses unsafe flags in a package you depend on by version, not in a local one, which is one more reason the modules live in a local package.
- **An extension-safe module depends only on extension-safe modules,** and an app extension links only extension-safe ones. The compiler checks the module it compiles, not what a dependency's functions call inside, so an unsafe dependency carries a `UIApplication.shared` call into an extension unchecked.
- **A module shared with a watch app or a macOS target imports only frameworks every platform it builds for has.** Put one platform's own code in its own module, linked only by that platform's targets, rather than `#if os(...)` branches through a shared one. Branches inside a shared module go untested on the platforms CI doesn't build; a separate module compiles only where it's used.
- **Pass each target's own identifiers into the modules: the App Group, keychain access group, URL scheme and bundle ID.** A module that hard-codes an App Group reads the wrong container, or none, in a target without that entitlement, and in tests. Entitlements belong to targets (`apple.md`, Project).
- **Link modules statically, the package default, unless several targets in one app link a large module and the size counts.** A static module costs nothing at launch, but each target that links it carries its own copy. Measure the app's size before switching that module to `.library(name:type: .dynamic, targets:)`, and record the choice.

## Resources

- **A module keeps its own resources, such as asset catalogs, string catalogs and fonts, and loads them from its own bundle: `Bundle.module`, never `Bundle.main`.** `Bundle.main` is the bundle of whatever is running: the app, an extension, the test runner or the preview host. A module that reads it finds nothing, or another target's file, anywhere but the app. Pass `bundle: .module` to `Image`, `Color`, `Text`, `String(localized:)` and font registration. A generator framework target uses `Bundle(for:)` with a class in the module.
- **Set `defaultLocalization` in the manifest once a module has strings.** SwiftPM refuses localized resources without it.
- **Only the app targets hold the app icon, launch screen and `Info.plist` strings.** They belong to the product, and a module can't supply them.

## Tests, fakes and previews

- **Each module has a test target beside it in the package, named `<Name>Tests`, that tests through the module's API.** CI then runs only the test targets of the affected modules (`any-tech.md`, CI), and a failure names one module. Tests through the API outlive refactors inside it; `@testable import` is for behaviour with no other way in.
- **Put a service's fake beside its protocol in the service module, inside `#if DEBUG`.** Tests, previews and the debug build's fake-data mode (`any-tech.md`, Design for verification) then share one fake, kept in step with the protocol it implements, and a Release build compiles it out. Helpers only tests use, such as fixtures and custom assertions, go in a `<Name>Testing` module that only test targets and other `Testing` modules depend on.
- **Run module tests without a host app.** Only tests that need a running app, such as UI tests or a test that needs an entitlement like a keychain access group, use the app as host. A hosted test launches the app first and runs its startup code, network calls and all, in every run. A package's test targets have no host.
- **Keep core and service protocol modules free of UIKit, AppKit and SwiftUI, and list macOS in the manifest's platforms at the release matching the iOS one.** Their tests can then run on a Mac, without the simulator boot that costs more than most modules' tests. `swift test` builds every target in the package, so it runs on a Mac only while every module builds for macOS; once a feature imports UIKit, run the tests with `xcodebuild test` on the package's scheme and an iOS simulator, where they still run without a host. Without the macOS entry, SwiftPM's old default macOS target fails availability checks on code that uses newer APIs.
- **Previews live in the feature module and use fakes, never live services.** Previewing from the module builds that module and its dependencies, not the app, and runs no app startup code. A preview on a live service makes network calls from the canvas and changes with the data.

## Checks

`checks/check-swift-modules.sh` reads the package's manifest and checks what a script can see: extension-safe modules depend only on extension-safe modules, no module depends on a feature except a `Root` module, a `Testing` module and tests, no shipping module depends on a `Testing` module, and each app extension in an XcodeGen spec links only extension-safe products. The plugin's README says how a repo opts in. Review covers the rest, such as what each target links and what each module makes public.
