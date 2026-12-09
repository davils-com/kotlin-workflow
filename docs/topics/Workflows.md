# Workflows

Every workflow has `permissions: {}` at the top and grants each job what it needs. A caller has
to grant at least the permissions listed here, because GitHub checks them for every job a
workflow could run before the first one starts.

## pipeline.yml

Plans, then calls the stages the plan names. `snapshot` and `release` publish only behind a
green check: the check of the same run, or the verdict of an earlier run of the same commit (see
below). A check that was skipped is no check, and the plan refuses `snapshot` or `release` without
the `check` stage. The last job, **Pipeline**, fails when a stage failed or was cancelled, and when
a snapshot or a release the plan started did not run; it passes when the rest succeeded or was
skipped on purpose. Require that one check.

### One check per commit

A release pushes the same commit three times: to `develop`, fast-forward to `main`, and as a tag.
Each push starts a run, and only the first one checks. The other two take its verdict.

1. The plan computes a **fingerprint**: the SHA-256 of the canonical JSON of the commit, the
   repository, the repository and commit of kotlin-workflow, and every option the check reads:
   `jdk`, `runs-on`, `working-directory`, `gradle` without `gradle.cache-write-branches`, `env`
   without the variable of `release.version-env`, `tools`, `native` and `check` without
   `check.reuse` and `check.reproducible.enabled`. It also states the **requirement** of the run:
   the runners of `policy.<event>.os`, the first one primary, and whether `check.reproducible` is
   on.
2. A green check, where every runner, the reproducible build and the natives it builds
   succeeded, gets a verdict from the job **Record the verdict**: the fingerprint, the commit, the
   kotlin-workflow, the run, the event and branch, its runners and whether it built reproducibly.
   A push to `develop` or `main` keeps it as the artifact `check-verdict-<fingerprint>` for
   `retention.verdict` days; a tag keeps none.
3. On a push to `main` and on a tag, the job **Find the check of this commit** asks the Actions
   API for the runs of the same workflow file that pushed the same commit to `develop` or `main`
   of the same repository. When one of them reports a failed check job in its latest attempt,
   that contradicts every verdict and the run checks itself. Otherwise it takes a verdict when
   - every check job of that run has finished,
   - the artifact of its fingerprint exists, has not expired, and was created while a job
     **Record the verdict** of that run ran, which then succeeded,
   - the verdict names this fingerprint, commit, repository, kotlin-workflow, run, event and
     branch and says success,
   - it names every runner this run asks for, by the same name and labels and with the same
     primary one, and the jobs API reports the check job of each as successful on those labels,
   - its reproducible build ran and succeeded when this run asks for one.

   A check on more runners than the tag asks for counts, so a project that widens `os` on
   `develop` only still reuses. What the job hands on is rebuilt from what it checked, never
   copied from the artifact.
4. While the check of such a run is still going, the job waits for it, up to
   `check.reuse.wait-minutes`, looking less often the longer it waits, and then checks itself.
   Anything else, from an API error or an incomplete list to a verdict that cannot be read,
   checks in the run as before. A lookup that failed fails the pipeline only when the check did
   not run either.
5. A tag changes what some tasks see: Kreate takes the version from the tag, so it is no
   snapshot, and the newest tag is the one being released. **Tag check** therefore runs the tasks
   of `check.reuse.tag-tasks` on every tag, with the version of the tag and the whole history,
   whether the check ran or was taken; by default Kreate's changelog check and its semantic
   version check, which read the tags and the history. A task the build does not have is left
   out, as the check of the tag would leave it out, unless `check.reuse.require-tag-tasks` asks
   for every one. The release waits for it.

Only these tasks see the version of the tag before a reused check publishes it. A project whose
check depends on the version, the tag or the event in other ways, such as a test that reads the
version, adds those tasks to `check.reuse.tag-tasks` or sets
`policy.tag.overrides.check.reuse.enabled: false`.

The step summary of the run names the run that verified the commit, and a release binds that
verdict to its artifacts. `check.reuse.enabled: false` turns the reuse off, for every event or,
through `policy.<event>.overrides`, for one.

The plan job reads the repository, and the lookup job reads the Actions runs, jobs and artifacts
(`actions: read`), which `actions: write` of the caller covers. A run that cannot name its
kotlin-workflow (`job.workflow_repository`, `job.workflow_sha`) reuses nothing, and its plan
refuses a release, which could not name the check behind it.

Inputs: `config-file`, `config`, `stages`, `dry-run`. Secrets, all optional: `MAVEN_USERNAME`,
`MAVEN_PASSWORD`, `SIGNING_KEY`, `SIGNING_KEY_ID`, `SIGNING_PASSWORD`.

Permissions: `contents: write`, `actions: write`, `security-events: write`, `id-token: write`,
`attestations: write`, `pages: write`, `pull-requests: read`.

### The trust rule for local builds

Kreate's local development mode installs unsigned builds with the version `X.Y.Z-local-SNAPSHOT`
on a developer's machine, and a project admits them with one trust rule in
`gradle/verification-metadata.xml`:

```xml
<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="true" reason="Builds installed by kreateLocalPublish are unsigned and exist on this machine only. Every other com.davils artifact is verified by its signature."/>
```

No CI build honours it. The setup of every job removes it first, before it exports the project's
environment and before anything could run Gradle. The step has no switch. It works on every
`gradle/verification-metadata.xml` of the checkout, in any letter case and through symbolic
links, on the files of `working-directory` and of `dependencies.verification.file`, and on the
`gradle` directories above `working-directory` in which Gradle may find the root of its build: up
to the checkout, or up to the root of the file system when `working-directory` lies outside it.

1. It refuses a file that is not UTF-8: one with a NUL byte, a UTF-16 or UTF-32 byte order mark,
   an `encoding` other than UTF-8, or bytes that do not decode. It also refuses the characters
   NEL (U+0085) and LINE SEPARATOR (U+2028), which XML 1.1 reads as line breaks.
2. It removes the rule by its exact text and drops the line it stood on, and keeps a copy of
   every file it changed under `RUNNER_TEMP`. Outside a runner the copies go to a directory of
   their own, which is removed when the step ends.
3. It reads the file the way Gradle does, as XML without namespaces, before and after the
   removal. It refuses a DOCTYPE, a declaration of any XML version other than 1.0, and any
   processing instruction (`<?…?>`; the XML declaration is none), which could hide an entry that
   the removal of the rule's text reveals. The file without the rule has to read exactly as before
   apart from the rule's entries: elements, attributes and text, white space between elements
   aside. A comment that the removal ends early, so that what followed it becomes an entry, fails
   this way. Each `<trust>` entry is then evaluated like
   Gradle evaluates it: `group`, `name`, `version` and `file`, an absent attribute matching
   anything, `regex` read like `Boolean.parseBoolean`, a pattern matching the whole value. An
   entry passes only when one of its attributes provably keeps every local build out: a group
   outside `com.davils`, a version without `-local-`, or a file name without `-local-` or ending
   in `-javadoc.jar` or `-sources.jar`. A file name counts only while `verify-metadata` is `true`:
   then the metadata of a local build, which names its files, needs a signature it does not
   have. With `verify-metadata` off, an entry that narrows only the file fails. Only a small part
   of the regular expression syntax counts as proof, the part Java and Python read alike: literal
   characters, flat character classes, groups, quantifiers and alternatives, and a negative
   lookahead `(?!…)` of literal characters at the start of a pattern with no alternative at its
   top level and no quantifier on the lookahead. Anything else, such as other lookarounds, `\Q`,
   `\p{..}`, inline flags, nested classes or class intersections, proves nothing, and an entry
   that relies on it fails. An entry that matches a local build such as
   `com.davils:lib:1.0.0-local-SNAPSHOT` fails as well; this check of samples backs up the proof
   and decides nothing on its own. So the exact rule's variants fail too, whether written with
   character references, in other letter case or as an equivalent pattern.
4. It refuses `org.gradle.dependency.verification` set to anything but `strict` in the
   `gradle.properties` of a build, of the directories above `working-directory`, and of the Gradle
   user home (`GRADLE_USER_HOME`, or `~/.gradle`).

The message names the file, the line and the entry. The step needs Python 3.8 or newer, and takes
`python3`, `python` or `py`, whichever is one, run isolated from the environment's Python paths.
The plan refuses a configuration that would weaken dependency verification:

- `--dependency-verification` or `-F` with anything but `strict`, which may follow as the next
  argument;
- `--write-verification-metadata` or `-M`;
- `org.gradle.dependency.verification` set to anything but `strict` in an argument (`-D`,
  `--system-prop`) or anywhere in the value of a variable, nested values included, and a variable
  named after it;
- a Gradle user home of its own, through `-g`, `--gradle-user-home` or `GRADLE_USER_HOME`, whose
  `gradle.properties` the setup does not read;
- an argument file (`@file`) in `GRADLE_OPTS`, `JAVA_OPTS`, `JAVA_TOOL_OPTIONS`,
  `JDK_JAVA_OPTIONS` or `_JAVA_OPTIONS`, which the plan cannot read.

The file stays modified in the working tree of the job and is never committed. Nothing in CI
reads it but Gradle: no step of these workflows compares the working tree with the commit, the
caches are keyed by the commit and the job, not by the file, the verdict fingerprint covers the
configuration, not the file, and both builds of the reproducible build see the same file. One task
of Kreate does look at the working tree: `kreateWorkspaceAffected` counts the modified file as a
change, so it marks more projects affected, never fewer, and these workflows do not run it. The
Dependency graph job of `security.yml` runs Gradle without the setup and removes the rule with
`actions/local-trust` itself, as does the preflight of a release, whose setup runs only when Gradle
lists the publications.

## dependencies.yml

Regenerates the lock files and the checksums of a pull request of Dependabot and commits them to
it. See [Dependency updates](Dependency-Updates.md).

The lock invocations run without the trust rule for local builds, like every CI build. Right before
`--write-verification-metadata`, and before the patch is taken in any case, the job puts back
exactly the files the setup removed the rule from, from the copies it kept: Gradle keeps the rule
when it rewrites the file from the committed one, while from the file without the rule the patch
would delete it from the repository. A file that changed since the setup is put back only when
Gradle is about to write it anew; any other change fails the job, because putting the file back
would lose it and keeping it would delete the rule. While Gradle writes verification metadata it
accepts whatever it resolves, so the rule changes nothing about that invocation; the pipeline of
the repaired commit removes the rule again and verifies every dependency.

Permissions: `contents: write`, `actions: write`, `pull-requests: read`. No secrets.

## Waiting for runners

A job that waits for a runner never times out: `timeout-minutes` counts from its start, and an
account may run only a few macOS jobs at a time. While a leg of the check waits, the snapshot or
the release behind it waits too, and so does every later run of the branch.

`pipeline.yml` therefore runs the job `watchdog` next to the check. It looks at the legs every 30
seconds and cancels the run when one has waited longer than `timeout.queue`, 30 minutes by
default; the error names the runner. A leg whose job does not exist yet, because the check still
waits for an earlier check of the commit, does not count. `timeout.queue: 0` switches the watch
off. It needs `actions: write`, which the caller grants already; without it the watch only warns.

GitHub gives up on a hosted runner of its own when it has none to hand out, such as macOS on arm64
in a shortage: after about 15 minutes the job fails with "The job was not acquired by Runner of
type hosted even after multiple attempts". The run then fails like any failed leg; run the failed
jobs again once runners are free.

## The configuration cache across runs

setup-gradle keeps the configuration cache in the Gradle cache only when a key encrypts it, because
the configuration cache can hold what the build read from the environment. Give the caller the
secret `GRADLE_ENCRYPTION_KEY`, any random string such as one from `openssl rand -base64 16`, and
pass it to `pipeline.yml`; the template does. A push then hands it to the check legs and the
snapshot build, which skip the configuration of a build that did not change: on kore's macOS leg
that is about 48 seconds a run. A pull request never gets the key, and a job that holds the
repository token or the signing key keeps the configuration cache off. Without the key the
configuration cache lives within a run, as before.

## check.yml

One job per runner of the matrix, each with the timeout of its runner in `timeout.check-os`,
60 minutes for `macos-latest` by default, or `timeout.check`:

1. checks out with the configured depth, `0` by default, because Kreate's semantic version check
   and its changelog read tags and history,
2. removes the [trust rule for local builds](#the-trust-rule-for-local-builds), sets up the JDK,
   Gradle and the tools of `tools`, and refuses a runner that holds local Kreate publications,
3. runs the tasks of its leg in one Gradle invocation, then each list of `check.invocations` as an
   invocation of its own. The primary leg runs `check.tasks` with `check.primary-tasks`; a further
   leg runs `check.secondary-tasks`, by default `kotlinWorkflowHostTests`: the JVM tests and the
   Kotlin/Native tests of the runner's own platform, from an init script of the workflow. A further
   leg links no test binary of another platform and leaves Detekt, the API dump, JS and Wasm tests
   and the assurance gate to the primary leg, which already did them. A project whose check differs
   per runner, such as a JNI library built with MSVC on Windows, sets `check.secondary-tasks: [check]`. On Windows Gradle is
   started from PowerShell, so the build sees the environment of Windows itself: Git Bash renames
   variables such as `SystemRoot`, and MSBuild starts no compiler when a build hands on both names,
4. on the primary leg, merges the SARIF files of Detekt and of the assurance gate into one run
   per tool and sends them to code scanning. Code scanning refuses a finding without a location,
   so a finding that names no file, such as one about a dependency, is filed under
   `code-scanning.fallback-location`, the version catalog by default,
5. writes test totals, line coverage and the assurance report to the job summary and keeps the
   report files as an artifact, by default only when the job failed. A job that failed names its
   failed tests as error annotations and in its summary, on every runner, so the reason is on the
   page of the run; `check.summary.failed-tests` limits how many.

`check.reproducible` adds a job that builds the same artifacts twice and compares their
checksums. Each build starts with `check.reproducible.clean-tasks` as a Gradle invocation of
its own, because Gradle does not order a clean before the tasks of an included build and would
delete what it just built.

A further leg writes the Gradle cache of its runner only on the branches of
`gradle.cache-write-secondary`, `main` by default: saving it costs a macOS or Windows leg one to
two minutes, and on `develop` it reads what `main` saved.

Permissions: `contents: read`, `security-events: write`, `pull-requests: read`. The only secret is
the optional `GRADLE_ENCRYPTION_KEY`, and only on a push; see [the configuration
cache](#the-configuration-cache-across-runs).

## security.yml

| Job | Does | Switch |
|---|---|---|
| Assurance and Trivy | `kreateAssurance` and `kreateTrivyScan` through Gradle, SARIF to code scanning | `security.gradle` |
| Repository scan | Trivy over the files of the repository, SARIF to code scanning, fails on `fail-on` and on secrets | `security.repository-scan` |
| SBOM | a CycloneDX SBOM as an artifact | `security.sbom` |
| Dependency review | fails a pull request that adds a vulnerable dependency | `security.dependency-review` |
| Dependency graph | submits the resolved Gradle dependencies, which feeds Dependabot alerts | `security.dependency-submission` |

By default a pull request runs the dependency review only, a push to `develop` the dependency
graph only, and the schedule everything.

Permissions: `contents: write` for the dependency graph, otherwise `read`;
`security-events: write`; `pull-requests: read`. No secrets.

## native.yml

Builds the native libraries of a project on one runner per platform of `native.runners` and keeps
each stage as the artifact `kotlin-workflow-native-<platform>`. `snapshot.yml` and `release.yml`
call it before they publish, and `check.yml` when `native.stages` lists `check`; a project without
`native.runners` never starts it. See [Native libraries](Native-Libraries.md).

Inputs: `plan`, `config-file`, `config`, `snapshot`, `version`, `upload`.

Permissions: `contents: read`, `pull-requests: read`. No secrets.

## snapshot.yml

Two jobs. `pipeline.yml` starts the first beside the check and the second once the check passed;
the input `part` (`stage`, `upload` or `all`) picks them for a caller of its own.

1. **Build the snapshot**, on `publish.runs-on`, without any secret and with the Gradle cache.
   With `native.runners`, the natives are built first and collected here; see
   [Native libraries](Native-Libraries.md). It sets `KREATE_SNAPSHOT=true` unless
   `snapshot.kreate-snapshot` is off, builds `publish.build-tasks`, lists the publications, reads
   the `maven-metadata.xml` of each publication and of its snapshot version from the snapshots
   repository without a token, and runs `publish.tasks` into a directory of the runner through the
   repository `KwStaging`, in one invocation. The metadata it read lets Gradle count the build on
   and keep the snapshots the repository lists; a repository that cannot be read without a token
   leaves the count to start at 1, which a consumer resolves all the same. The directory is kept as
   the artifact `kotlin-workflow-snapshot` for one day.
2. **Publish the snapshot**, on `runs-on`, with the repository token: it takes every file of that
   artifact up to the snapshots repository, `release.upload.threads` at a time, tried again as a
   release is, the metadata of the versions and then of the artifacts last. It starts no build and
   restores no cache.

The upload runs in the environment `snapshot.environment`; restrict that environment to the
development branch. Uploads never run in parallel and are never cancelled. `snapshot.smoke` builds a
consumer project against the snapshot afterwards. In its arguments `{version}` is the snapshot
version, `{repository}` the snapshots repository and `{releases-repository}` the releases
repository. A snapshot can depend on a released artifact of its own group, such as a develop
build of Kreate on a released kore, so a consumer that filters the group to one repository
lists both:

```kotlin
exclusiveContent {
    forRepositories(maven(snapshots), maven(releases))
    filter { includeGroupAndSubgroups("com.davils") }
}
```

Permissions: `contents: read`, `pull-requests: read`. Secrets: `MAVEN_USERNAME`,
`MAVEN_PASSWORD`.

## release.yml

| Job | Does |
|---|---|
| Gate | The tag is on `release.gate.branch`, equals the version in `release.gate.version-file`, and is no snapshot |
| Natives | With `native.runners`: builds the natives of the version on a runner per platform, see [Native libraries](Native-Libraries.md) |
| Preflight | Lists the publications and looks each one up in the releases repository, without credentials |
| Publish | Builds without secrets, uploads the missing publications signed, file by file, attests provenance, an SBOM and the check. Runs in `release.environment`, which is the approval gate |
| Smoke | Downloads every file as a consumer, verifies the attestations, optionally builds a consumer project |
| GitHub release | Creates the release with generated notes or with the notes of `kreateChangelogNotes`, and names the run that verified the commit |

Called from `pipeline.yml`, the release gets the `verdict` of the check that verified the commit.
Its summary names that run and the fingerprint, and with `release.attest.check` every subject of
`release.attest.subjects` gets an in-toto test-result attestation
(`https://in-toto.io/attestation/test-result/v0.1`): the run as `url`, the fingerprint as the
`sha256` digest of its configuration, the commit, and the check jobs that passed. The smoke job
verifies it on the served files.

A releases repository refuses to overwrite a file, so an upload that broke off cannot simply run
again: konfetti 2.1.0 was lost when the connection reset in the middle of a klib, which the
repository kept. The preflight tells three states apart: a publication that is missing is
uploaded, one that is listed in its `maven-metadata.xml` is skipped, and one whose version
directory exists without being listed is partial.

With `release.upload.mode: staged`, the default, a partial publication is resumed. Gradle
publishes the release into a directory of the runner, with the signing key and without the
repository token, and every file then goes up on its own:

- A missing file is uploaded, tried again `release.upload.retries` times on a network error, a
  5xx or a 429, `release.upload.backoff-seconds` apart and doubling, and read back. An upload that
  broke off is looked up first, so a file the repository stored whole counts as done.
- A file the repository holds unchanged is skipped. A signature of an earlier run is kept when
  the signing key made it, because a signature differs on every run.
- A file the repository holds with other content, or stored incompletely, stops the job: that
  version cannot be released any more, so release a new one.
- The `maven-metadata.xml` of every publication goes up last, the root of a multiplatform library
  after its platforms, merged with the versions the repository lists. A consumer, and the
  preflight, see a version only once every file of the release exists.

Running the failed job again resumes the release. The build of a resumed release has to make the
same files as the first one did, which a reproducible build does; Kreate builds reproducibly.

With `release.upload.mode: gradle` Gradle uploads to the repository directly, as before 2.0.0: a
partial publication stops the job, and its version is lost. An upload through Gradle, and that of
a snapshot, is tried again `publish.retries` times.

`release.publications.discovery: auto` asks Gradle for the publications of every project of the
build. A composite build, or a build that needs a fixed order, lists them with `explicit`.

With `dry-run`, the gate takes the declared version and only warns about the branch, the build
runs, and nothing is uploaded, attested or released.

Inputs: `plan`, `config-file`, `config`, `version`, `dry-run`, `verdict`.

Permissions: `contents: write`, `id-token: write`, `attestations: write`,
`pull-requests: read`. Secrets: `MAVEN_USERNAME`, `MAVEN_PASSWORD`, and the signing secrets
unless `release.sign` is off.

## docs.yml

Builds with Dokka through Gradle (`docs.engine: dokka`) or with Writerside
(`docs.engine: writerside`, `docs.writerside.instance`), and deploys the result to GitHub Pages.

Permissions: `contents: read`, `pages: write`, `id-token: write`, `pull-requests: read`.

## benchmark.yml

Runs `benchmark.tasks`, appends the comparison Kreate writes to the job summary and keeps it as
an artifact.

Permissions: `contents: read`, `pull-requests: read`.
