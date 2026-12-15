# Sobelow Action

Run [Sobelow](https://github.com/sobelow/sobelow) on an Elixir or Phoenix
project. The default scan checks the working tree. Opt into a pull request
review to see what changed between two commits.

## Review pull requests

A change in a controller can expose an unchanged helper to request data. The
job summary shows the old and new confidence, the review state and the path to
the helper. The Action also annotates up to ten new, unsuppressed findings on
added lines, giving priority to higher confidence. Moving a finding down a
few lines leaves it in the unchanged count.

```yaml
name: Sobelow review
on: pull_request

permissions:
  contents: read

jobs:
  review:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0
          persist-credentials: false
      - uses: sobelow/action@main
        with:
          review: true
          report: false
          # Optional, once the base branch has a reviewed v2 baseline
          # baseline: .sobelow-baseline.json
```

Pin the Action to a trusted commit containing review support in production.
The existing `v1` tag predates this feature. Use the `pull_request` event and
keep the default checkout ref. Full history supplies both event commits and
their common ancestor for identifying added lines.

The Action reads the base and head SHAs from the event and scans separate
copies of those commits. It uses one pinned Sobelow build, ignores
`.sobelow-conf` and never runs Mix in either project. With `baseline` set,
both scans use the file from the **base commit**, even if the PR edits or
deletes it. The path is relative to the repository, including when using
`--root`. Omitting it starts with no accepted findings.

Find the [review summary](https://github.com/sobelow/sobelow/blob/2994eb24743aafd7fcc5382584fc4f9392b30507/bench/REVIEW.md)
on the workflow run. The Action posts no PR comments and keeps source
expressions and review notes out of the summary. Set `report: false` as
above for just the summary and warnings. The default `report: true` also
writes the head's `results.sarif` for a comparable pair. Keep that file
private unless you intend to share the trace details it can contain. The
Action refuses to overwrite an existing SARIF file in review mode.

| Exit | Meaning |
| --- | --- |
| 0 | The head passed the configured policy. |
| 1 | An unsuppressed head finding met the exit threshold, even if it already existed on the base. |
| 2 | The review could not complete. Check the summary for missing history, invalid inputs, incomplete coverage or unexamined reviews. |

Review mode runs with `--private --no-config --strict --threshold low --exit high`.
Use `flags` to change `--exit` to `low`, `medium` or `high` (a bare `--exit` means
`low`). Both scans also accept `--root` (`-r`, repository-relative), `--workspace`,
`--only`, `--ignore` (`-i`), `--no-router`, `--include-mix-tasks` and
`--include-scripts`. For example, `flags: '--root apps/shop --exit medium'`
selects one app. Unsupported flags, skips, file exclusions and higher display
thresholds fail the review.

## Scan the working tree

Existing workflows can keep using the default single scan. It installs
Sobelow from Hex, accepts [CLI flags](https://github.com/sobelow/sobelow#options)
and writes `results.sarif`. The separate
[upload step](https://docs.github.com/en/code-security/how-tos/find-and-fix-code-vulnerabilities/integrate-with-existing-tools/upload-sarif-file)
sends findings to GitHub code scanning.

```yaml
name: Sobelow
on: push

permissions:
  contents: read
  actions: read
  security-events: write

jobs:
  scan:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: sobelow/action@v1
      - uses: github/codeql-action/upload-sarif@v4
        with:
          sarif_file: results.sarif
```

To print findings to stdout and ignore the Config category, replace the
scan and upload steps with this step.

```yaml
- uses: sobelow/action@v1
  with:
    report: false
    flags: '-i Config'
```

## Test locally

```sh
docker build -t sobelow-action-test .
bash test/review.sh
```

The review tests use a disposable Git repository and run the image with
networking disabled. Set `CONTAINER_ENGINE=podman` to use Podman instead.
