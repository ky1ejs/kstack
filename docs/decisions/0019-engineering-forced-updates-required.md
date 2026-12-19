# 0019: A forced update screen is required in every installed client

Date: 2026-12-14

## Context

Decision 0015 made three engineering rules required. Its API rule lets a breaking schema change through only with a `breaking-api` label, and tells you to remove an old field once no supported client version uses it. Nothing defined which client versions are supported, or how one stops being supported. A server changes on every deploy, but an app on a user's phone or Mac stays the build it was until the user updates, and nothing made them update. The repo owner asked that every app shipped as a client build to a host we don't own, iOS, macOS and any similar client, build in a force update screen from the very start, with a version check at launch, so a later breaking API change can force people onto a new version.

## Choice

- A fourth required rule, **Forced updates** (`any-tech.md`, Forced updates; `SKILL.md`, Required rules), under 0015's terms: an agent doesn't depart from it on its own judgment, and only the repo's owner departs, in writing.
- It covers every client installed on devices we don't control: Apple-platform, Android, Windows and Linux apps, browser extensions, and command-line or desktop tools users install. A client with no screen stops with a message. A library or SDK inside someone else's app that calls our API is covered with no screen of its own: it sends its own name, the platform and its version, checked against a minimum kept per SDK name and platform, and returns the refusal to the host app as a documented error. Supporting old SDK versions for longer is a default, not required. A web front end served from our own servers is out of scope, because the next page load fetches the new build; one that sends its version reloads when the server refuses it.
- The client checks at launch and on returning to the foreground against a minimum version per platform, served by the API (in its schema), remote config or, for a client that calls no API of ours, a small hosted file, never compiled in. Versions compare as numbers, not strings. The client sends its version on every API request, and the server refuses one below the minimum with one error the schema declares, not HTTP 426, and that error shows the same screen. A request with no version is served as before unless the owner decides otherwise.
- The check is built in from the client's first pull request, and the server checks the version before authentication and request validation.
- The screen blocks the app and offers only the update. The check fails open when it can't reach the server; the server's refusal still forces the update once the network is back.
- The forcing path's contract never breaks, label or not: the version check, how a request carries the version, and the refusal error. A person decides when to raise the minimum, once the new build is available to every user; an agent doesn't raise it on its own.
- `apple.md` adds the Apple parts: which version keys to send, which install source the button opens, and where the check sits among the modules. No script checks the rule; the cold reviewer does.

## Reason

- **From the first pull request:** only a build that contains the check can be forced off. Every build shipped before it stays in use as long as its users keep it, and each one holds the API contract in place. Adding the check at the first breaking change is too late for every build already out.
- **Server-side minimum, per platform:** a minimum compiled into the client can't move, and platforms number and release their builds on their own schedules.
- **Launch, foreground and the server's refusal:** apps stay suspended for days, so a launch check alone misses them, and the refusal catches any build whose check failed open.
- **Fail open:** a check that fails closed turns an outage of one endpoint, or a phone on a plane, into every install refusing to start.
- **A person raises the minimum:** raising it locks users out until they update, which is a product decision with costs an agent can't weigh.
- **Required, not default:** a client that ships without the check can never get its oldest builds back, so the rule's cost shows up only after it's too late to follow it.

## Trade-offs

- Every client carries a screen most users never see, and a version endpoint the server keeps forever.
- A user who can't update, such as one on an OS version the new build drops, is locked out when the minimum moves past them.
- Clients already shipped without the check gain it only from their next release; builds before that stay unforced.

## What would reopen it

A platform whose store or runtime forces updates on its own reliably enough that the check adds nothing, or a store policy that rejects a blocking update screen.
