# Publish Runner Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A project chooses the runner of the jobs that build and publish its artifacts with `publish.runs-on`, so a
Kotlin/Native library can publish from macOS while every other job stays on Linux.

**Architecture:** `actions/plan/defaults.yml` gains the key. `actions/plan/plan.jq` resolves an empty value to the
global `runs-on`, so the workflows read one resolved value. `release.yml` (`preflight`, `publish`) and
`snapshot.yml` (`publish`) take their runner from it.

**Tech Stack:** GitHub Actions reusable workflows, jq, bash (3.2 compatible), bats, yq, actionlint, zizmor,
Writerside.

**Spec:** `docs/superpowers/specs/2026-12-08-publish-runner-design.md`

## Global Constraints

- Work on `feature/publish-runner`, branched from `develop`. Commit signed; never push without the user's go-ahead.
- Conventional Commits in English with the area as scope, e.g. `feat(release): ...`. No co-author trailers.
- Every option lives in `actions/plan/defaults.yml`, with a comment where its meaning is not obvious.
- Unset, everything behaves exactly as today. A new key with no changed default is not breaking: 1.3.0.
- `publish.runs-on` takes the same values as the global `runs-on`: a string, a runner label. Ruling: the spec says
  "a label or a list of labels", but the global `runs-on` is a string in the schema, and the plan's type check
  rejects a list for it; the new key follows the global one.
- Before every commit: `scripts/lint.sh && scripts/check-pins.sh && bats tests` passes.

## Review Focus

- A policy override for one event only, `policy.tag.overrides.publish.runs-on: macos-latest`, moves the publishing
  jobs of a tag and of no other event. Test in Task 1.
- Setting `publish.runs-on` must not change the check fingerprint: the runner of the publishing jobs is not part of
  what the check verified, and a changed fingerprint would make a tag recheck instead of reusing the verdict of
  `main`. Test in Task 1.
- A project with a self-hosted global `runs-on` and no `publish.runs-on` publishes on its self-hosted runner, as
  today. Test in Task 1.
- A list for `publish.runs-on` stops the plan with a message naming the path. Test in Task 1.
- `smoke` and `github-release` keep the global runner even when `publish.runs-on` is set. Test in Task 2.

---

### Task 0: Tools

- [ ] **Step 1: Install the tools CONTRIBUTING.md names**

Run: `brew install bats-core yq shellcheck actionlint zizmor`
Expected: each of `bats`, `yq`, `shellcheck`, `actionlint`, `zizmor` is on the PATH.

- [ ] **Step 2: Run the baseline**

Run: `scripts/lint.sh && scripts/check-pins.sh && bats tests`
Expected: everything passes on the unchanged branch. A failure here is recorded, not fixed, and is not caused by
this plan.

### Task 1: The key and its resolution

**Files:**
- Modify: `actions/plan/defaults.yml` (the `publish:` block, around line 224)
- Modify: `actions/plan/plan.jq` (the `$merged | ... as $config` pipeline, around line 228)
- Test: `tests/plan.bats`

**Interfaces:**
- Produces: the plan's `config` output always carries `.publish["runs-on"]` as a non-empty string: the project's
  value, or the global `.["runs-on"]` when the project leaves it empty.

- [ ] **Step 1: Write the failing tests in `tests/plan.bats`**

```bash
@test "the publishing jobs run on the global runner unless a project names one" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.publish["runs-on"]')" = "ubuntu-latest" ]
}

@test "the publishing jobs follow a changed global runner" {
  push_to develop
  export KW_CONFIG='runs-on: self-hosted'
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.publish["runs-on"]')" = "self-hosted" ]
}

@test "a project moves the publishing jobs to their own runner" {
  push_to develop
  export KW_CONFIG='publish: { runs-on: macos-latest }'
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.publish["runs-on"]')" = "macos-latest" ]
  [ "$(config '.["runs-on"]')" = "ubuntu-latest" ]
}

@test "an override moves the publishing jobs of one event only" {
  cat >"$KW_CONFIG_FILE" <<'YAML'
policy:
  tag:
    overrides:
      publish: { runs-on: macos-latest }
YAML
  tag 4.2.0
  plan
  [ "$(config '.publish["runs-on"]')" = "macos-latest" ]
  : >"$GITHUB_OUTPUT"
  push_to develop
  plan
  [ "$(config '.publish["runs-on"]')" = "ubuntu-latest" ]
}

@test "the runner of the publishing jobs is a label, not a list" {
  push_to develop
  export KW_CONFIG='publish: { runs-on: [self-hosted, macOS] }'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"publish.runs-on: expected string, got array"* ]]
}

@test "the runner of the publishing jobs leaves the fingerprint alone" {
  push_to develop
  plan
  base="$(output_value fingerprint)"
  : >"$GITHUB_OUTPUT"
  echo 'publish: { runs-on: macos-latest }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value fingerprint)" = "$base" ]
}
```

- [ ] **Step 2: Run them and watch them fail**

Run: `bats tests/plan.bats --filter 'publishing jobs|runner of the publishing'`
Expected: the first four and the fingerprint test fail on `null` or an unknown option `publish.runs-on`; the list
test fails on the message, which today reads `publish.runs-on: unknown option`.

- [ ] **Step 3: Add the key to `actions/plan/defaults.yml`**

In the `publish:` block, with this comment:

```yaml
  # The runner of the jobs that build and publish: the preflight and the upload of a release and the
  # upload of a snapshot. Empty means `runs-on`. A Kotlin/Native library that targets macOS
  # publishes from macos-latest, because only macOS builds every target of its release.
  runs-on: ""
```

- [ ] **Step 4: Resolve it in `actions/plan/plan.jq`**

In the `$merged | ... as $config` pipeline, next to the `dry-run` and `version-env` lines:
`| .publish["runs-on"] = (if (.publish["runs-on"] | length) > 0 then .publish["runs-on"] else .["runs-on"] end)`.
`fingerprint_input` stays unchanged: it does not read `publish`.

- [ ] **Step 5: Run the tests**

Run: `bats tests/plan.bats`
Expected: all pass.

- [ ] **Step 6: Commit**

```bash
git add actions/plan/defaults.yml actions/plan/plan.jq tests/plan.bats
git commit -m "feat(plan): name the runner of the publishing jobs"
```

### Task 2: The publishing jobs run on it

**Files:**
- Modify: `.github/workflows/release.yml` (`jobs.preflight.runs-on`, `jobs.publish.runs-on`)
- Modify: `.github/workflows/snapshot.yml` (`jobs.publish.runs-on`)
- Test: create `tests/runners.bats`

**Interfaces:**
- Consumes: `.publish["runs-on"]` of the plan's `config` (Task 1), always non-empty.

- [ ] **Step 1: Write the failing test file `tests/runners.bats`**

License header and `load helpers` as in the other test files.

```bash
publishing='${{ fromJSON(inputs.plan || needs.plan.outputs.config).publish.runs-on }}'
global='${{ fromJSON(inputs.plan || needs.plan.outputs.config).runs-on }}'

@test "a release builds and uploads on the runner of the publishing jobs" {
  [ "$(yq '.jobs.preflight.runs-on' "$repository_root/.github/workflows/release.yml")" = "$publishing" ]
  [ "$(yq '.jobs.publish.runs-on' "$repository_root/.github/workflows/release.yml")" = "$publishing" ]
}

@test "a snapshot uploads on the runner of the publishing jobs" {
  [ "$(yq '.jobs.publish.runs-on' "$repository_root/.github/workflows/snapshot.yml")" = "$publishing" ]
}

@test "the smoke test and the GitHub release stay on the global runner" {
  [ "$(yq '.jobs.smoke.runs-on' "$repository_root/.github/workflows/release.yml")" = "$global" ]
  [ "$(yq '.jobs.github-release.runs-on' "$repository_root/.github/workflows/release.yml")" = "$global" ]
}
```

- [ ] **Step 2: Run it and watch it fail**

Run: `bats tests/runners.bats`
Expected: the first two tests fail, the third passes.

- [ ] **Step 3: Change the three `runs-on` lines to read `.publish.runs-on`**

- [ ] **Step 4: Run the whole check**

Run: `scripts/lint.sh && scripts/check-pins.sh && bats tests`
Expected: all pass, actionlint and zizmor report nothing.

- [ ] **Step 5: Decide on a macOS leg for the self-test**

Read `actions/setup/action.yml`, `actions/publish/action.yml` and `actions/publications/action.yml` and the scripts
they call. If a step only works on Linux (apt, GNU-only flags of `sed`, `date`, `stat` or `readlink`, bash 4
features), add a macOS job to `.github/workflows/self-test.yml` that runs `actions/setup` and the publication
listing against the fixture, modelled on its existing Windows job, and fix what it shows. Otherwise record the
ruling "no macOS leg: no Linux-only step found" in the ledger.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/release.yml .github/workflows/snapshot.yml tests/runners.bats
git commit -m "feat(release): publish on the runner of the publishing jobs"
```

### Task 3: Documentation and changelog

**Files:**
- Modify: `docs/topics/Configuration.md` (a new section after "Native libraries")
- Modify: `CHANGELOG.md` (a new `## 1.3.0 - 2026-12-08` section above 1.2.3, under `### Added`)
- Modify: `docs/superpowers/specs/2026-12-08-publish-runner-design.md` (the "label or a list of labels" line,
  per the ruling in Global Constraints)

- [ ] **Step 1: Write the section "Kotlin/Native targets"** in `Configuration.md`: what `publish.runs-on` does, that
  empty means `runs-on`, that it changes no fingerprint, and one example for a library with `linuxX64`,
  `macosArm64` and `mingwX64`:

```yaml
policy:
  push-develop: { os: [ubuntu-latest, macos-latest, windows-latest] }
  push-main: { os: [ubuntu-latest, macos-latest, windows-latest] }
  tag: { os: [ubuntu-latest, macos-latest, windows-latest] }
publish:
  runs-on: macos-latest
```

  State that every leg runs the full check and Kotlin skips the tests of targets its host cannot run, and that
  Linux ARM64 cannot run Kotlin/Native and has no leg. Links out of the documentation are full URLs.

- [ ] **Step 2: Write the changelog entry** in the style of 1.2.3: a bold first sentence, then what changes for a
  project.

- [ ] **Step 3: Run the whole check**

Run: `scripts/lint.sh && scripts/check-pins.sh && bats tests`
Expected: all pass.

- [ ] **Step 4: Commit**

```bash
git add docs/topics/Configuration.md CHANGELOG.md docs/superpowers/specs/2026-12-08-publish-runner-design.md
git commit -m "docs: publish a Kotlin/Native library from macOS, for 1.3.0"
```
