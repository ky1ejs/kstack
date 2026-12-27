<!-- Source: https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/templates/github/pull_request_template.md. check-copies.sh compares a repo's copy with it. -->
<!--
Fill in every section. Write "None" in one that doesn't apply, so a reader can tell it was considered.
The title says what users get, because release notes come from titles. Label a breaking change `breaking-change` and a feature `enhancement`.
These comments don't show on the pull request.
-->

## Before

<!-- Describe in plain words what a user or reader sees on the base branch. -->

## After

<!-- Describe what a user or reader sees with this change. Link the issue or task this closes. -->

## How

<!-- The approach in a few sentences, and where a reviewer should start reading. -->

## Screenshots and recordings

<!-- For a change a person sees (a screen, page, UI state, generated image or output a person reads): a screenshot for a state, a short video or GIF for a flow or animation, before and after where something changed. Render from fake data, never a real account. Keep captures out of the branch: attach them to this description, or link them from where the repo's CI uploads them; a path inside the repo doesn't render here. If nothing a person sees changes, say so in one line. If a capture couldn't be made, say why. -->

## Evidence

<!-- One line per acceptance criterion: the criterion, the command that verified it, and its output trimmed to the lines that show the result. The command must measure the criterion itself, not something near it. When the change adds asynchronous work (a call to another service included), stored state or outside input, also add one line per case that applies from the engineering rules (any-tech.md, Interruptions, errors and outside input), with the test that shows its outcome. -->

- **Criterion:** `command`: result

## Not verified

<!-- What you couldn't check, and why. Include any interruption, error or input case from Evidence that has no test. "Nothing" only when every criterion and case has evidence. -->

## Rules, decisions and follow-ups

<!-- An engineering rule this change departs from, and why its reason doesn't hold here. Decision records this adds or changes. Gaps left for later, with a link to each follow-up. -->

## Merge order

<!-- For a stacked pull request: the pull request this is based on, and the order to merge them. Otherwise "Not stacked." -->
