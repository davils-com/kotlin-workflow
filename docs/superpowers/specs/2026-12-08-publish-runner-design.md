# Publish Runner: Design

## Intent

The Davils libraries gain the Kotlin/Native targets `linuxX64`, `macosArm64` and `mingwX64`, in the order
kotlin-workflow, Kreate, Kore. A Kotlin Multiplatform release publishes every target from one Gradle build, because
the Gradle module metadata of the root publication names every target. Only a macOS host can be relied on to build
the `macosArm64` klib, so the jobs that build and publish a release or a snapshot must be able to run on macOS while
every other job stays on Linux.

## Goals

- A project chooses the runner of the jobs that build and publish its artifacts, separately from `runs-on`.
- Unset, everything behaves as today.
- The native tests of a project run on their own host through the existing check matrix, for example
  `os: [ubuntu-latest, macos-latest, windows-latest]`. That works today and needs no change; the documentation
  shows it.

## Non-goals

- `linuxArm64`. Kotlin/Native has no Linux ARM64 host, so the target is dropped from the whole chain.
- Publishing one release from several runners.
- Per-leg tasks in the check matrix. Every leg runs the full `check`; the runners of public repositories are free.
- Cross-compiling Apple klibs on Linux. It may work since Kotlin 2.2.20, but it is unverified for projects that use
  the platform libraries.

## Approaches

1. **A runner key for publishing (chosen).** `publish.runs-on` names the runner of the jobs that build publications.
   Small, explicit and opt-in.
2. **Set the global `runs-on` to macOS.** Needs no change, but moves security, docs, the verdict and the dependency
   jobs to macOS as well, where Docker is missing and minutes run slower.
3. **Cross-compile on Linux.** Needs no change if it works. Unverified and outside our control; rejected for now.

## Design

- `actions/plan/defaults.yml` gains `publish.runs-on: ""`. It takes the same values as `runs-on`: a runner label,
  a string, because the schema types the global `runs-on` as a string too. The plan rejects every other type, as
  the schema does for every key.
- The plan resolves it: empty means the value of `runs-on`. The workflows read only the resolved value.
- `release.yml` runs `preflight` and `publish` on it. `preflight` lists the publications and must see the same
  targets as `publish`, so both share the runner. `snapshot.yml` runs its publishing job on it.
- `smoke`, `github-release`, `plan` and `gate` keep their runners. `smoke` resolves the release as a JVM consumer.
- Tests: `plan.bats` covers the default, an override with a label, a policy override for one event and a rejected list. A
  pipeline test checks that `preflight`, `publish` and the snapshot publishing job read the resolved key.
- Documentation: the reference of the configuration, an example for a Kotlin/Native library (check matrix plus
  `publish.runs-on: macos-latest`) and the changelog. This is a new key with no breaking change, so it ships as
  1.3.0.

## Left to the builder

- The wording of the documentation and the exact test names.
- Whether `self-test.yml` needs a macOS leg to prove that `actions/setup` and `actions/publish` work there. Add one
  if either action has a step that only works on Linux.
