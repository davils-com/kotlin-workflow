# Configuration

## The layers

A run resolves its configuration from four layers, each merged over the one before:

1. the defaults in [`actions/plan/defaults.yml`](https://github.com/davils-com/kotlin-workflow/blob/main/actions/plan/defaults.yml),
2. the project's file, `.github/kotlin-workflow.yml` unless the `config-file` input names another,
3. the `config` input of the caller, a YAML string,
4. `policy.<event>.overrides` of the event that started the run.

Maps merge key by key. Lists and single values replace what was there.

The defaults file is the schema as well. A key that is not in it, or a value of another type,
stops the plan job and names the path, such as `check.taskz: unknown option`. Every problem of a
configuration is reported at once. A number is accepted where a string is expected, so
`version: 25` and `version: "25"` are the same. Two maps are free-form: `env`, and
`schedule.crons`.

The defaults file carries a comment for every key that needs one. It is the reference.

## Events

The plan turns the GitHub event into one of eight names, and each has a policy:

| Name | When |
|---|---|
| `pull-request` | a pull request |
| `push-develop` | a push to `branches.develop` |
| `push-main` | a push to `branches.main` |
| `push-other` | a push to any other branch |
| `tag` | a pushed tag |
| `schedule` | a cron of the caller |
| `merge-group` | a merge queue |
| `workflow-dispatch` | a manual run |

```yaml
policy:
  push-develop:
    stages: [check, snapshot, security]
    os: [ubuntu-latest, windows-latest, macos-latest]
    overrides:
      check:
        reproducible: { enabled: true }
```

- `stages` lists what runs: `dependencies`, `check`, `security`, `snapshot`, `release`, `docs`,
  `benchmark`.
- `os` lists the runners of the check stage. The first is the primary leg: it alone runs
  `check.primary-tasks`, sends SARIF to code scanning and writes the summary. An entry is a
  runner label, or `{name: ..., runs-on: [...]}` for a set of labels. Every further leg runs
  `check.secondary-tasks`, the tests only its platform can run, instead of `check.tasks`. A push to `develop` or
  `main` and a tag check on `ubuntu-latest`, `windows-latest` and `macos-latest` by default, every
  other event on `ubuntu-latest`. A list replaces the default as a whole. A leg that waits longer
  than `timeout.queue` for its runner cancels the run; see
  [Waiting for runners](Workflows.md#waiting-for-runners).
- `overrides` changes any other key for this event. It cannot change `policy` or `version`.

The triggers themselves stay in the workflow file of the project. GitHub reads `on:` before any
job runs, so no configuration can change it.

## What can skip a run

- **Ignored paths.** When a push, a pull request or a merge group changes nothing but paths that
  match `paths.ignore`, every stage except `docs` is skipped. The check of the pipeline still
  reports success, so a required check never waits. A tag, a schedule and a manual run are never
  filtered.
- **Drafts.** `pull-request.drafts: false` skips every stage while a pull request is a draft.
- **The `stages` input.** A manual run can name its stages; that replaces the policy and the path
  filter. `snapshot` and `release` need `check` next to them: the plan refuses them alone.
- **A verdict of the same commit.** On a push to `main` and on a tag the check is taken from an
  earlier run that checked the same commit with the same configuration; see
  [One check per commit](Workflows.md#one-check-per-commit).

## Schedules

A workflow file may carry several crons. `schedule.crons` maps a cron to its stages; a cron that
is not listed starts `policy.schedule.stages`.

```yaml
schedule:
  crons:
    "0 4 * * 0": [benchmark]
```

## The version of a release

For a tag the plan takes the version from the tag name, without `release.tag.prefix` and, with
`release.tag.allow-v`, without a leading `v`. It hands that version to every Gradle invocation in
the environment variable `release.version-env`, `CI_COMMIT_TAG` by default, which is where a
Kreate project that sets `version { environment = "CI_COMMIT_TAG" }` reads it.

## Native libraries

`native.runners` lists a runner for every platform of a JNI library. The stages of
`native.stages` then build the natives there first and publish them with the library; see
[Native libraries](Native-Libraries.md). Each entry is `{platform, runs-on}`, and the plan
refuses an unknown platform, a platform listed twice and an entry without a runner.

## Kotlin/Native targets

A Kotlin Multiplatform release publishes every target from one Gradle build, because the module
metadata of the library names every target. Kotlin compiles the klib of an Apple target on Linux
too, as the release of konfetti 2.1.0 did, but only macOS links and tests it. When a build needs
macOS to publish, `publish.runs-on` moves the jobs that build and publish to their own runner: the
preflight and the upload of a release and the upload of a snapshot, together with the consumer
build that a snapshot runs after its upload. Empty, the default, means `runs-on`. The smoke test
of a release, the GitHub release and every other job stay on `runs-on`. The runner of the
publishing jobs is not part of what a check verifies, so it changes no
[fingerprint](Workflows.md#one-check-per-commit). The reproducible build of the check runs on
`runs-on` too, so it proves that the build is reproducible on that runner, not on the runner that
builds the published artifacts.

A publishing job on macOS waits for a macOS runner, and every later snapshot or release of the
branch waits behind it; see [Cost](Cost.md) before you choose it.

The tests of a native target run only on a host of that target. Every leg of the check runs the
full `check`, and Kotlin skips the tests of the targets its host cannot run, so the default legs
of `develop`, `main` and a tag, one for each operating system, cover `linuxX64`, `macosArm64` and
`mingwX64`. A build that publishes from macOS adds:

```yaml
publish:
  runs-on: macos-latest
```

Kotlin/Native does not run on Linux on ARM64, so `linuxArm64` has no leg of its own; see
[Kotlin/Native target support](https://kotlinlang.org/docs/native-target-support.html).

## Calling one stage

Every stage workflow takes the same `config-file` and `config` inputs and plans for itself when
`pipeline.yml` did not:

```yaml
jobs:
  check:
    uses: davils-com/kotlin-workflow/.github/workflows/check.yml@COMMIT # v1.3.0
    permissions:
      contents: read
      security-events: write
      pull-requests: read
    with:
      config: |
        check:
          tasks: [build]
```
