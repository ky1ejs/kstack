# 0016: Apple-platform apps keep their modules in one local Swift package, extension-safe by default

Date: 2026-12-13

## Context

The engineering rules covered the Xcode project (generated, not committed), signing and platform services, but said nothing about splitting an app into modules. The human asked for iOS guidance on modules for encapsulation, and on other targets (extensions, widgets, a watch app, an App Clip, tests, previews) using a subset of them. The rules already require a generated project, services behind interfaces, a fake-data mode, dead code checks on every part, and CI that tests only the targets a change affects; modules are where those meet.

There are two common ways to declare a module: a target of a local Swift package, or a framework target in the generator's spec (XcodeGen or Tuist).

## Choice

- Modules are targets of one local Swift package in the repo. The generated project declares only the products (the app, extensions, widgets, watch app, App Clip and UI tests), each linking the package products it needs. A generator framework target is the exception, for what a package target can't do (mixed Swift and Objective-C in one module, a build phase script), recorded each time. A Tuist repo that uses Tuist's module caching may record the opposite choice for every module.
- Four kinds of module with one dependency direction: core, services (protocol module plus a `<Name>Live` module), shared UI, and `<Name>Feature` modules. Features never depend on features; the app targets, or one `<Name>Root` module, compose them. Test-only helpers go in `<Name>Testing` modules that only tests depend on.
- Every module is compiled extension-safe (`-application-extension` through `unsafeFlags` in the package, `APPLICATION_EXTENSION_API_ONLY` on a framework target) unless it wraps an API extensions can't use, and an extension-safe module depends only on extension-safe modules.
- `apple-modules.md` holds the rules, as an area of its own beside `apple.md`, so a session working on signing doesn't read them.
- `checks/check-swift-modules.sh` checks what the manifest shows: the extension-safe chain, the feature and `Testing` directions, and which products each app extension in an XcodeGen spec links.

## Reason

- A package target is a compiler-enforced boundary whose dependencies are declared in a short, reviewable manifest, and SwiftPM refuses a cycle between targets. The package builds and tests without the project (with `xcodebuild` on the package's scheme, or `swift test` while every module builds for the host), and the layout is the same under XcodeGen or Tuist, so the generator choice and the module layout don't depend on each other. Framework targets in a spec need the generated project to build anything, and their boundaries are spread through project settings.
- One dependency direction makes cycles impossible and lets each target take a subset. The name suffixes are there so a reader and a script can see the layer without opening the module.
- Extension-safe by default costs nothing for most code, and code written for the app is often wanted by a widget or extension later. The compiler checks only the module it compiles, so the chain between modules needs its own check.
- SwiftPM has no setting for the extension-only API restriction, so it goes through `unsafeFlags`, which SwiftPM refuses only in a package depended on by version. The modules live in a local package, so this holds. The engineering tests build a package that depends on such a package by path, with the real `swift` where CI has one.

## Trade-offs

- `unsafeFlags` reads as alarming, and the modules can't be published as a versioned package without replacing it (for example with `@available(*, unavailable)` wrappers or a separate safe target). Moving modules to their own package is already a point where the rules say to version it like a dependency.
- Naming conventions (`Feature`, `Root`, `Testing`, `Live`) are a convention, not a language rule. A repo that names layers differently can't use the check's feature and `Testing` rules as they stand.
- The check reads XcodeGen specs only. It can't read which products a Tuist project links, nor what a third-party product an extension-safe module depends on calls; review covers both.
- Static linking, SwiftPM's default, copies a shared module into each target that links it. The rules keep static as the default and leave dynamic to a measured, recorded exception.

## What would reopen it

SwiftPM gaining a supported setting for the extension-only API restriction, Xcode building extension-linked package targets with that restriction on its own (then the flag is redundant), or a repo where Tuist's module caching or a build system such as Bazel owns the module graph.
