# 0022: Pull requests use one description template from the engineering plugin

Date: 2026-12-17

## Context

Three parts of kstack ask for things in a pull request's description, each in its own words. The agent loop's authors write an evidence section, a "not verified" list and captures of visible changes (LOOP.md step 6). The cold reviewer reads the description for those three and flags them when missing (REVIEW.md, Evidence). The engineering rules ask for a stated reason when a change departs from a rule, a named follow-up for a gap the change leaves, and merge order when one pull request is stacked on another. Nothing gave those parts one layout, so each pull request put them somewhere different, a person reading one didn't know where to look, and a pull request opened outside the loop often had none of them. The repo owner asked for a standard pull request template in kstack, built around the screenshot, GIF and recording guidance it already has.

## Choice

- The engineering plugin ships `templates/github/pull_request_template.md`, with a `Source:` line as 0016 sets out. Its sections: before and after, how, screenshots and recordings, evidence, not verified, rules, decisions and follow-ups, and merge order. Every section is filled in, with "None" where one doesn't apply.
- It is a default rule in `any-tech.md` (Repository), not a required one: a repo can name a reason its own template suits it better.
- `github.md` puts it at `.github/pull_request_template.md`, one template, and says that an agent reads the file and writes in its sections, since GitHub fills the description in only in its web UI and in `gh pr create` without a body.
- `check-github-repo.sh` reports a repo with no template in `.github/`, the root or `docs/`, or in its owner's public `.github` repository.
- The agent loop's authors write their description in the repo's template where it has one. The cold reviewer flags a section left out or left as the template's placeholder, as non-blocking.
- kstack uses the template for its own pull requests.

## Reason

- **One place for each part:** a reviewer, person or agent, finds the evidence, the captures and the departures where it expects them, and sees at once when one is missing.
- **"None" over deleting a section:** an empty section shows the author considered it; a missing one could be either.
- **Default, not required:** a missing section costs one review comment, and a repo can always add it later. 0015 keeps required rules to those whose cost shows only once it's too late.
- **The agent reads the file:** agents open pull requests through the API or with a body they write, so GitHub never fills the template in for them.
- **Non-blocking in review:** the evidence rules already block where it matters, on a criterion left unproven; the layout itself only helps the reader.

## Trade-offs

- Small pull requests carry several "None" sections.
- The template's comments stay in the raw description of a pull request opened in the web UI, hidden on the page.
- The template is in English and written for GitHub; another host needs its own copy in the place it reads one.

## What would reopen it

A repo host that applies templates to pull requests opened through its API, which would make the agent's read of the file unnecessary, or a need for different templates per kind of change, such as releases or dependency updates.
