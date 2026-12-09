# Cost

Standard runners are free for public repositories. For private ones a macOS minute costs about
ten times a Linux minute and a Windows minute nearly twice, so the defaults lean on Linux and
spend Windows and macOS minutes only where a platform problem has to show before a release.

| What | Default | Change it with |
|---|---|---|
| Runners of the check | Ubuntu, Windows and macOS for a push to `develop` or `main` and a tag, Ubuntu for everything else | `policy.<event>.os` |
| Reports, SARIF, coverage | on the first runner only | the order of `os` |
| Checks per commit | one: a push to `main` and a tag take the verdict that `develop` left for the same commit and check, and a tag adds only its tag tasks on one Linux runner | `check.reuse` |
| Detekt, API check, coverage | in the same Gradle invocation as the tests, on the first runner only | `check.tasks`, `check.primary-tasks` |
| Further runners of the check | only the tests the runner alone can run: JVM tests and the native tests of its platform, no foreign links | `check.secondary-tasks` |
| Push and pull request of one branch | the template starts a run on push for `develop`, `main` and tags only | the `on:` block |
| Documentation changes | skip every stage but docs | `paths.ignore` |
| Superseded runs | a new push cancels the run of a pull request, never a publication | the `concurrency` block |
| Gradle cache | written by pushes to `main` and `develop`, on Windows and macOS by pushes to `main` only, read everywhere else, off with secrets | `gradle.cache-write-branches`, `gradle.cache-write-secondary` |
| Configuration cache | on; kept from one push to the next with the secret `GRADLE_ENCRYPTION_KEY` | `gradle.configuration-cache` |
| Snapshot | built beside the check with the Gradle cache; after the check only the upload, several files at a time, on `runs-on` | `release.upload.threads` |
| Report artifacts | only when the job failed, kept 7 days | `check.reports.upload`, `retention.reports` |
| Full security scan | weekly | the cron of the caller, `policy.schedule` |
| Pull request security | dependency review only, no JDK | `policy.pull-request.overrides` |
| Dependabot repairs | only for a Dependabot pull request that changes the version catalog | `dependencies.catalog`, `dependencies.triggers` |
| Native runners | none; with `native.runners` one job per platform, for snapshots and releases only, after the check and, for a release, after the gate | `native.stages` |
| Native stages | kept 7 days, long enough for an approval | `retention.native` |
| Time limit | 45 minutes for check, release and native runners, 60 for a macOS leg, less elsewhere | `timeout`, `timeout.check-os` |
| Waiting for a runner | 30 minutes per leg of the check, then the run is cancelled | `timeout.queue` |

The plan job is the only fixed cost of a run: a checkout and two scripts on Linux. A push to
`main` and a tag add a short Linux job that looks for the verdict of the commit; while the check
of `develop` is still running it waits, at most `check.reuse.wait-minutes`, which costs Linux
minutes but saves the matrix. Push `main` and the tag after the check of `develop` is green and
the wait is a few seconds.

By default a push to `develop` or `main` and a tag check on Linux, Windows and macOS; pull
requests stay on Linux, and a platform problem shows on `develop` before a release. A project
that targets the JVM alone, or that cannot spend macOS minutes, narrows the lists:

```yaml
policy:
  push-develop: { os: [ubuntu-latest] }
  push-main: { os: [ubuntu-latest] }
  tag: { os: [ubuntu-latest] }
```

An account may run only a few macOS jobs at a time, and a job that waits for a runner has no time
limit of its own. The watchdog of the pipeline cancels a run whose leg waited longer than
`timeout.queue`, so a waiting macOS leg no longer holds the branch; see
[Waiting for runners](Workflows.md#waiting-for-runners). A macOS leg takes
`timeout.check-os.macos-latest`, 60 minutes by default.
