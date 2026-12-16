# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## 2.2.0 - 2026-12-16

### Added

- **`timeout.smoke`** sets the timeout of the consumer check of a release, "Resolve the release
  as a consumer", in minutes. It was fixed at 20 and is 30 by default now.

### Changed

- **The GitHub release waits for the consumer check.** It is created only when "Resolve the
  release as a consumer" passed or `release.smoke.enabled` is false. Until now it ran beside the
  check, so a release whose served files failed their verification was announced all the same.
  A consumer check that runs out of time now announces nothing.
- **The optional legs of the check start after the snapshot build.** The account runs only a few
  macOS jobs at a time, and on a push to develop the optional macOS leg could take the runner
  that a snapshot built on macOS (`publish.runs-on: macos-latest`) waited for, until GitHub gave
  up on it after 15 minutes. Nothing waits for the optional legs, so they now queue behind it.

### Fixed

- **The consumer check of a large multiplatform release finishes.** It ran `gh attestation
  verify` once per artifact and predicate type, one after the other, and downloaded the
  publications one by one too: for the 103 artifacts of a release that took 7 minutes to
  download and more than 6 minutes per predicate type, so the check ran out of its 20 minutes.
  The new `actions/verify-attestations` downloads the bundles of the first artifact and the
  trusted root of Sigstore once and verifies every artifact offline against them, adding the
  bundles of an artifact that the pool does not name yet. Offline verification checks the same
  signer, repository, predicate type and digest. `actions/download-release` downloads eight
  publications at a time.

## 2.1.1 - 2026-12-15

### Fixed

- **A snapshot publishes from macOS.** `actions/snapshot-stage` deduplicated the publication
  listings with `mapfile`, a builtin of bash 4 that the bash 3.2 of macOS runners lacks, so a
  library that sets `publish.runs-on: macos-latest`, as a Kotlin/Native library with a cinterop
  for macOS must, failed in "Stage the snapshot" with `mapfile: command not found`. It reads the
  listings line by line now. `scripts/check-portability.sh` refuses the builtins and expansions
  of bash 4 and 5 in every script of the repository, and the lint runs it.

## 2.1.0 - 2026-12-15

### Added

- **MSYS2 packages on Windows.** `tools.packages.msys2` (and `native.tools.packages.msys2`) lists
  packages that `actions/setup` installs into the MSYS2 at `C:\msys64` with
  `pacman -S --noconfirm --needed`, such as `mingw-w64-x86_64-openssl` for the MinGW import
  libraries a Kotlin/Native `mingwX64` build links against. Chocolatey has none of them. When a
  package is listed, `C:\msys64\mingw64\bin` goes on the PATH of the later steps, so that a test
  binary finds its DLLs. A Windows runner without MSYS2 fails the setup instead of skipping the
  packages.

## 2.0.3 - 2026-12-10

### Fixed

- **Trivy installs again on Windows.** The runner image `windows-2025-vs2026` no longer ships
  `unzip` with Git Bash since its version 20261207, and the install script of Trivy unpacks the
  Windows release with it, so every Windows leg with Trivy failed in "Install Trivy". Where
  `unzip` is missing, `actions/setup` now puts a stand-in on the path that hands the archive to
  the tar of Windows, which reads zip archives.

## 2.0.2 - 2026-12-09

### Fixed

- **A tag no longer waits for the optional legs of the run it takes the check from.** The verdict
  of a push waited for the optional check, so the tag of a commit on main waited up to
  `check.reuse.wait-minutes` for a macOS leg it did not need, gave up and checked again: Kreate's
  5.9.1 lost half an hour. `verdict` now records the required runners as soon as they passed, and
  the new job `optional-verdict` ("Record the verdict with the optional legs") replaces it once
  the optional check ended, naming the legs that passed. A tag that asks for an optional runner
  waits for that job while the run is still checking on it; one that does not takes the verdict
  at once. The pipeline stays green when the new job fails, as it does for the optional check.

## 2.0.1 - 2026-12-09

### Fixed

- **The snapshot of a composite build.** The snapshot build listed the publications with a task
  name given at the root, which does not reach the included builds, so Kreate's snapshot failed
  with "Task 'kotlinWorkflowPublications' not found". It now asks the project of each task of
  `publish.tasks` by its path, and a list that fails only warns: the builds of the snapshot are
  then counted from 1, as when the repository cannot be read without a token.

## 2.0.0 - 2026-12-09

It changes defaults and removes the docs stage, which `CONTRIBUTING.md` counts as breaking.

### Changed

- **Develop, main and tags check on Linux, Windows and macOS by default.** The `os` lists of
  `push-develop`, `push-main` and `tag` are `[ubuntu-latest, windows-latest, macos-latest]`, the
  hosts of every Kotlin/Native target; a pull request and every other event stay on Linux. On
  develop and main macOS is optional (see below); a tag needs it. A project that names its own
  `os` lists keeps them. **Breaking** for a project that relied on the Linux-only default.
- **Further legs of the check run only the tests of their platform.** Every leg but the first
  runs the new `check.secondary-tasks`, by default `kotlinWorkflowHostTests`: the JVM tests and the
  Kotlin/Native tests of its own platform, added by an init script of the workflow. Such a leg no
  longer links the test binaries of other platforms, which Kotlin then skipped, and leaves Detekt,
  the API dump, JS and Wasm tests and the assurance gate to the first leg. On kore the macOS leg
  took 32 minutes for a check whose Linux leg took 6. **Breaking** for a project whose check
  differs per runner, such as a JNI library built with MSVC on Windows: it sets
  `check.secondary-tasks: [check]`.
- **Further legs write the Gradle cache on `main` only.** `gradle.cache-write-secondary` names the
  branches, `[main]` by default; saving the cache cost a macOS or Windows leg one to two minutes of
  every push to `develop`.
- **A snapshot is built beside the check and uploaded without Gradle.** `snapshot.yml` has two
  jobs: a build without any secret, with the Gradle cache, that runs while the check runs and
  publishes into a directory kept as an artifact of the run, and an upload with the repository
  token after the check passed, which starts no build and takes the files up several at a time on
  `runs-on`. The build reads the metadata of the snapshots repository without a token, so Gradle
  counts the build on as before. On kore the snapshot held the critical path for 9 minutes after
  the check. `MAVEN_USERNAME` and `MAVEN_PASSWORD` of `snapshot.yml` are optional now, and its new
  input `part` runs one of the two jobs.
- **A release uploads file by file and resumes one that broke off.** With the new default
  `release.upload.mode: staged`, Gradle publishes the release into a directory of the runner, with
  the signing key and without the repository token, and every file then goes up on its own: tried
  again on a network error, a 5xx or a 429 (`release.upload.retries`,
  `release.upload.backoff-seconds`), read back, and skipped when the repository already holds it
  unchanged. Running a failed release again resumes it. A file the repository holds with other
  content stops the release and says to release a new version. The `maven-metadata.xml` of every
  publication goes up last, merged with the versions the repository lists, so a version is listed
  only once every file of the release exists. konfetti 2.1.0 was lost to a connection reset in the
  middle of its macOS klib, which this resumes. `release.upload.mode: gradle` keeps the direct
  upload. A resume needs a rebuild that is byte for byte the same: the JVM jars, POMs and sources
  of kore 3.3.0 rebuilt elsewhere were, its klibs were not, because a klib holds the absolute paths
  of its sources. A rerun of the release job builds in the same path on the same runner, so its
  klibs match; a klib built in another place stops the release as a conflict.

### Removed

- **The docs stage.** `docs.yml`, the job `docs` of `pipeline.yml`, the stage name `docs`, the
  options `docs.*` and `timeout.docs` are gone, and `push-main` runs `[check]`. A configuration
  that still names them fails the plan. A change that touches only ignored paths now skips every
  stage. The caller no longer grants `pages: write`. **Breaking.**
- **The Writerside documentation of this repository** and its workflow `self-docs.yml`. Every
  option is described in `actions/plan/defaults.yml`, every workflow in its header comment.

### Added

- **Optional runners.** The new `policy.<event>.optional-os` names runners of `os` that hold
  nothing up, `[macos-latest]` for `push-develop` and `push-main`, `[]` everywhere else. Their
  legs run in the new job `optional-check` of `pipeline.yml`, beside the check: the snapshot does
  not wait for them, and a leg that fails, or that GitHub finds no hosted runner for (it gives up
  after about 15 minutes), leaves the pipeline green with a warning. The verdict waits for them
  and names a leg only when the jobs API reports its job as passed, so a tag takes the verdict of
  `main` only when macOS passed there and checks on every runner itself otherwise. Whenever the
  release stage runs, every runner is required. The primary runner cannot be optional; a name
  that is not in `os` is ignored. `check.yml` takes the input `optional`, which sets
  `continue-on-error` and leaves out the natives and the reproducible build.
- **The watchdog of the queue.** The new job `watchdog` of `pipeline.yml` cancels the run when a
  required leg of the check waits longer than `timeout.queue` for its runner, 30 minutes by default, and
  names the runner. A job that waits for a runner never times out on its own, so a waiting macOS
  leg held every later run of a branch. It uses `actions: write`, which the caller grants already.
- **Several files at a time.** The staged upload of a release and the upload of a snapshot take
  `release.upload.threads` files at a time, 8 by default: the artifacts first, then the module
  files, then the POMs, a file before its signature and checksums, the metadata last. A staged
  release publishes all its tasks in one Gradle invocation.
- **The configuration cache across pushes.** With the optional secret `GRADLE_ENCRYPTION_KEY`,
  which the template passes, setup-gradle keeps the configuration cache of the check legs and the
  snapshot build from one push to the next. A pull request never gets the key.
- **A timeout per runner.** `timeout.check-os` sets the timeout of a check leg by its runner
  label, `macos-latest: 60` by default; other legs keep `timeout.check`.
- **Retries of an upload through Gradle.** A snapshot, and a release with
  `release.upload.mode: gradle`, try a failed upload again `publish.retries` times, 2 by default.

### Fixed

- **The preflight finds an upload that broke off before the POM.** It looked for the POM of an
  unlisted version, so a publication of which only the klib had arrived counted as free. It now
  looks at the version directory. A direct upload cannot resume such a release, and the message
  says to release a new version instead of naming directories to delete.

## 1.3.0 - 2026-12-08

### Added

- **A Kotlin/Native library can publish from macOS.** `publish.runs-on` names the runner of the
  jobs that build and publish: the preflight and the upload of a release and the upload of a
  snapshot. Only macOS builds the klib of `macosArm64`, and a multiplatform release publishes
  every target from one build. Empty, the default, keeps these jobs on `runs-on`, so nothing
  changes for a project that does not set it. The consumer build of a snapshot runs in its upload
  job and moves with it; the smoke test of a release, the GitHub release and every other job stay
  where they were, the reproducible build of the check among them. The runner changes no fingerprint, so a tag still takes the verdict
  of `main`. The configuration guide shows a library with `linuxX64`, `macosArm64` and
  `mingwX64`, tested on a leg for each operating system.

## 1.2.3 - 2026-12-07

### Changed

- **Newer actions.** `github/codeql-action/upload-sarif` v4.39.3 → v4.39.5, which only moves the
  default CodeQL bundle to 2.27.6, and `actions/dependency-review-action` v5.0.0 → v5.0.1, which
  reports errors of the compare endpoint better and updates an existing pull request comment in
  `on-failure` mode. The Dependency review job leaves the comment off, so its results do not
  change. Every other action was already on its newest release.
- The fixture the self-test runs the workflows against builds with Gradle 9.9.3, the version the
  libraries move to. The JDK stays at 25: neither Gradle 9.9.3 nor Kotlin 2.5.0 needs a newer one.

### Fixed

- **A patch for Dependabot that creates something other than a plain file can no longer slip
  through.** Its created files went through a pipe into `grep --quiet`, which may exit before the
  other end has written everything; under `pipefail` the writer died of `SIGPIPE` and a match
  counted as none. The created files are now checked without a pipe.
- **A native stage whose manifest names the right platform no longer fails by chance.** Its
  `native.properties` reached `grep --quiet` through a pipe in the same way and is now read without
  one.

## 1.2.2 - 2026-12-06

### Security

- **Removing the trust rule for local builds can no longer bring hidden entries to light.** The
  setup removes the rule by its exact text, and a processing instruction or a comment around that
  text could end early once it was gone: an entry hidden inside became real, while a copy of the
  rule moved into a comment. A swap that revealed any `com.davils` entry other than a local build,
  such as one for an unsigned version without checksums, passed the check and reached Gradle. The
  setup now refuses every processing instruction in verification metadata, the XML declaration
  aside, and requires the file without the rule to read exactly as before apart from the rule's
  entries. This mirrors the check of Kreate's local development mode.

## 1.2.1 - 2026-12-05

### Security

- **CI never trusts a local build of Kreate.** Kreate 5.7.0 lets a developer build Davils
  libraries locally as unsigned `X.Y.Z-local-SNAPSHOT` versions, which a project admits with one
  trust rule in `gradle/verification-metadata.xml`. CI honoured that rule as well, so a remote that
  served an unsigned `-local-SNAPSHOT` would have been trusted on the paths Kreate cannot exclude.
  As its first step, before the project's environment and before anything could run Gradle, the
  setup now removes the rule by its exact text from every `gradle/verification-metadata.xml` of the
  checkout, found in any letter case and through symbolic links, and from those in the
  directories above `working-directory` where Gradle may find the root of its build. It then reads
  each file as Gradle does and fails the job when a `<trust>` entry is not provably closed to
  every local build: a variant of the rule, whether written with character references, in other
  letter case or as an equivalent pattern, as well as a pattern in syntax Java and Python read
  differently. A negative lookahead counts as proof only at the start of a pattern, with literal
  content, no alternative beside it and no quantifier on it. A file name counts only while
  `verify-metadata` is `true`. A check against sample local builds backs up the proof and decides
  nothing on its own. The step refuses a file that is not UTF-8, declares an XML version other
  than 1.0 or a DOCTYPE, or contains NEL or LINE SEPARATOR, and a `gradle.properties` of the
  build, of the directories above it or of the Gradle user home that switches dependency
  verification off. It has no switch and needs Python 3.8 or newer, which it runs isolated from
  the environment's Python paths. Outside a runner it keeps its copies in a directory of its own
  and removes it afterwards. The Dependency graph job and the preflight of a release remove the
  rule through the new action `actions/local-trust`, and the regeneration of the checksums for
  Dependabot puts back exactly the files the setup changed before Gradle writes the metadata, so
  the patch it commits keeps the rule.
- **The plan refuses a configuration that weakens dependency verification.**
  `--dependency-verification` or `-F` with anything but `strict`, `--write-verification-metadata`
  or `-M`, `org.gradle.dependency.verification` set to anything but `strict` in an argument or
  anywhere in a variable, nested values included, a Gradle user home of its own (`-g`,
  `--gradle-user-home`, `GRADLE_USER_HOME`), and an argument file in `GRADLE_OPTS` or the Java
  option variables fail the plan. `-F strict`, `--system-prop=org.gradle.dependency.verification=strict`
  and variables such as `CFLAGS=-MD` pass.

## 1.2.0 - 2026-12-05

### Added

- **A commit is checked once, not three times.** A release pushes one commit to `develop`, to
  `main` and as a tag, and each run checked it in full: kapi spent 32 + 22 + 41 minutes on the same
  commit. A green check now leaves the artifact `check-verdict-<fingerprint>`, and the runs of
  `main` and of the tag take it instead of checking again. The fingerprint is the SHA-256 of the
  commit, the commit of kotlin-workflow and every option the check reads; the verdict counts only
  when its runners include those of the run, its reproducible build ran where the run asks for
  one, and the jobs API reports every check job it relies on as green. While the check of
  `develop` still runs, the run waits up to `check.reuse.wait-minutes` (30) and then checks
  itself, as it does whenever anything is in doubt: an error or an incomplete answer of the API,
  a verdict that a job other than the one recording verdicts wrote, or a failed check of the same
  commit in another run. `check.reuse.enabled: false` turns it off.
- **Tag check.** A tag changes what some tasks see, so every tag runs the tasks of
  `check.reuse.tag-tasks`, by default `kreateChangelogCheck` and `kreateApiSemverCheck`, with the
  version of the tag in a job of its own, and the release waits for it. A task the build does not
  have is left out, unless `check.reuse.require-tag-tasks` asks for every one.
- **The release names the check that verified it.** Its summary and its GitHub release name the
  run and the fingerprint, and every artifact gets an in-toto test-result attestation of that
  verdict, which the smoke job verifies. `release.attest.check` switches it off, and `release.yml`
  takes the verdict as the new optional input `verdict`.
- `retention.verdict` (90 days) keeps the verdicts.

### Fixed

- **A skipped check no longer lets a snapshot or a release through.** Both started when the check
  of their run succeeded or was skipped, so a run without the check stage published a commit
  nobody had checked. They now need a green check of the run or a verdict that the lookup found;
  the plan refuses `snapshot` or `release` without `check`, and the job Pipeline fails when a
  planned snapshot or release did not run.

## 1.1.4

### Added

- **A native runner sets a JDK of its own.** An entry of `native.runners` takes
  `jdk: {distribution, version}`, which replaces `jdk` on that runner. Temurin publishes no JDK 25
  for Windows on ARM, so konnect's natives for `windows-aarch64` could not even set up Java; with
  `jdk: {distribution: microsoft}` the runner takes the OpenJDK of Microsoft.

### Fixed

- **A failed setup no longer hides behind a template error.** When a step before them failed, the
  steps of the setup that set up Visual Studio read the empty list of tools and stopped the job
  with "Error reading JToken from JsonReader", which buried the message of the step that failed.

## 1.1.3

### Fixed

- **Next to Visual Studio, CMake compiles with cl again.** 1.1.2 put the LLVM of Visual Studio
  first on the `PATH` for its clang-tidy, and with it its `clang` and `clang++`, so CMake built the
  JNI library of konnect with `clang++` in GNU mode instead of with `cl`, without the hardening of
  MSVC. The LLVM of Visual Studio now goes behind the entries `vcvarsall.bat` puts in front of the
  `PATH`, after `cl` and ahead of the LLVM the Windows runner carries, the setup fails when another
  clang-tidy comes before it, and `tools.msvc` sets `CC` and `CXX` to `cl` unless the job set them.

## 1.1.2

### Fixed

- **clang-tidy next to Visual Studio is the clang-tidy of Visual Studio.** With `tools.msvc`,
  `tools.clang-tidy` took the LLVM 20 that the Windows runner carries in `C:\Program Files\LLVM`.
  clang-tidy reads the headers of the STL of Visual Studio, which refuses a Clang older than its
  own, so every C++ file of konnect failed with "STL1000: Unexpected compiler version, expected
  Clang 22 or newer" and "cannot use 'try' with exceptions disabled". The LLVM that Visual Studio
  ships for the architecture of the runner now comes first on the `PATH`.

## 1.1.1

### Fixed

- **Setting up Visual Studio leaves long variables alone.** cmd.exe prints no variable of 8191
  characters or more in full; it cuts it off and runs the next one into it. The resolved
  configuration of a project with `native` is that long, so `tools.msvc` read it as changed by
  `vcvarsall.bat` and handed the cut-off value to every later step, where the check of the
  Windows runner failed with "Bad JSON escape sequence". Such variables are now kept away from
  cmd.exe, and only what `vcvarsall.bat` changed in the environment of cmd.exe is handed on.

## 1.1.0

### Added

- **Natives built per platform and published with the library.** A project that publishes a JNI
  library per platform with Kreate 5.5.0 lists a runner for each platform in `native.runners`.
  `snapshot.yml` and `release.yml` then build the natives there first, in the new `native.yml`,
  with `native.stage-task`, `kreateJniStage` by default, keep each stage as an artifact, and hand
  them all to the publishing build with `-Pkreate.jni.stage` and `-Pkreate.jni.publishPlatforms`.
  A release builds them after its gate with the version of the tag, discovers the platform
  publications and uploads them before the library. `native.stages` lists `check` to try the
  native build on every check. A project without `native.runners` runs as before.
- **`tools.msvc`, `tools.ninja` and `tools.clang-tidy`.** `msvc` sets up the developer
  environment of Visual Studio for the architecture of a Windows runner, `ninja` and
  `clang-tidy` install the tools where they are missing. `native.tools` adds tools to the native
  runners only.

- **`{releases-repository}` in the arguments of a consumer build.** The consumer build of a
  snapshot learned only the snapshots repository, so a consumer that keeps `com.davils` to one
  repository could not resolve a snapshot that depends on a released artifact of the group: a
  develop build of Kreate failed with "Could not find com.davils:kore-core:2.1.1". The argument is
  replaced by `publish.repository.releases-url`, for the consumer to list next to `{repository}`.

### Fixed

- **The build asks the GitHub API with a token.** Gradle got no `GITHUB_TOKEN`, so Kreate's
  standards audit shared the anonymous rate limit of the runner's address, and the check of the
  Kreate 5.3.0 tag failed once with HTTP 403 from `api.github.com`. The builds of `check.yml`,
  `security.yml` and of a snapshot now read the token of their job as `GITHUB_TOKEN`. The builds
  of `release.yml` still get none, because the tokens of its jobs write.
- **The smoke check of a release reads klibs.** It expected a JAR for every publication that is not a
  POM, so the release of a Kotlin Multiplatform library failed on the klib of its Wasm publication
  with "kore-core-wasm-js-2.0.0.jar is missing from the release". It now downloads the file the
  packaging of the POM names, a klib, an AAR or a WAR, and a JAR for any other packaging, and
  verifies the provenance of klibs, AARs and WARs as well as of JARs.
- **A release guard of the build sees the release branch.** The publish job of `release.yml` checked
  out only the tag, so `kreateReleaseGuard` of Kreate, which checks again that the tag is on
  `origin/main`, stopped every release before the upload with "Git could not tell whether the
  release tag is part of origin/main". The job now checks out the whole history, as the gate does.

## 1.0.0

The first version: one pipeline for the Kotlin projects that build with Kreate.

### Added

- **`pipeline.yml`** plans a run from its event and calls the stages; it ends in one status check.
- **`dependencies.yml`** repairs a pull request of Dependabot that changes the version catalog: it
  regenerates the lock files and the verification metadata, commits them to the pull request and
  starts the pipeline on the new commit. The job that runs the build cannot write, and the job
  that commits accepts nothing but lock files and checksums.
- **`check.yml`** builds and verifies on a matrix of runners, sends the SARIF of Detekt and of the
  assurance gate to code scanning and summarises tests and coverage.
- **`security.yml`** runs Kreate's assurance gate and Trivy scans, a repository scan, an SBOM, the
  dependency review of a pull request and the dependency graph.
- **`snapshot.yml`** publishes `<version>-SNAPSHOT` to `repo.davils.com/snapshots`.
- **`release.yml`** releases a tag to `repo.davils.com/releases`: gate, preflight, signed upload,
  provenance and SBOM attestations, a consumer smoke test and the GitHub release. A dry run
  rehearses it.
- **`docs.yml`** builds with Dokka or Writerside and deploys to GitHub Pages.
- **`benchmark.yml`** runs the benchmarks against their baseline.
- **A configuration** in `.github/kotlin-workflow.yml`, validated against the defaults, with a
  policy per event that sets the stages, the runners and any other option.
- **Templates** for the caller workflow, the configuration and Dependabot.
- **The documentation** as a Writerside project, published to GitHub Pages.
