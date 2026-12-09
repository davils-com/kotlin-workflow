# Security

## Where secrets exist

- `security.yml`, `docs.yml`, `benchmark.yml`, `dependencies.yml` and `native.yml` declare no
  secret. The code they build, its tests and its dependencies cannot read one. `check.yml` and the
  build of a snapshot take one, the optional `GRADLE_ENCRYPTION_KEY` that encrypts the
  configuration cache in the Gradle cache, and only on a push to a branch; a pull request never
  meets it, and no repository token or signing key reaches them.
- The natives of a snapshot or a release are built by `native.yml`, without a secret and without
  any Gradle cache, because they are published as they are. The publishing job takes them only
  after checking that every platform came from the runner declared for it, and Kreate checks
  each against the manifest of its runner: group, artifact, version, the SHA-256 of every file
  and, for a release, the commit.
- `snapshot.yml` and `release.yml` build first and upload afterwards. The repository token and
  the signing key are inputs of the single upload step and exist nowhere else in the job. A
  snapshot is built in a job of its own, without any secret, while the check runs; the job with
  the repository token only takes its files up after the check passed and starts no build.
- A job that holds a secret restores no Gradle cache and keeps the configuration cache off:
  a cache was written by another job, and the configuration cache would store the credentials.
- The build of `check.yml`, of `security.yml` and of a snapshot reads the token of its job as
  `GITHUB_TOKEN`, so that a build that asks the GitHub API, as Kreate's standards audit does,
  gets a rate limit of its own. That token reads the repository and, in `check.yml` and
  `security.yml`, writes code scanning; GitHub gives a pull request from a fork or from
  Dependabot one that only reads. The builds of `release.yml` get no token: there it could
  write attestations or the repository.
- A release runs in an environment. Give it required reviewers; a snapshot's environment is
  restricted to the development branch.
- The workflows read the secrets `MAVEN_USERNAME`, `MAVEN_PASSWORD`, `SIGNING_KEY`,
  `SIGNING_KEY_ID` and `SIGNING_PASSWORD`. The caller passes them, usually from organisation
  secrets. A secret of the same name in the environment of a job wins over what the caller
  passed: that is how the `snapshot` environment gets a token that writes snapshots only, and
  how a signing key can live in the `release` environment alone.

## Who may write

- `dependencies.yml` is the one workflow that commits to a branch. The job that runs the build
  of the new versions has no permission to write; the job that commits runs no code of the
  project and accepts a patch only when it touches nothing but lock files and the verification
  metadata, as plain files. It acts for pull requests that Dependabot opened from a branch of
  the repository itself, never for a fork.

## What a release proves

- The tag is on the release branch and equals the version the project declares.
- The commit passed the check: in the same run, or in an earlier run of the same commit whose
  verdict the release took. A skipped check never lets a snapshot or a release through.
- On a tag, the tasks that read the tag, `check.reuse.tag-tasks`, passed with its version.
- Every artifact is signed, and carries a build provenance attestation, an SBOM attestation and
  a test-result attestation that names the run which verified the commit and the fingerprint of
  its check.
- The smoke job downloads the files without credentials and verifies them:

```bash
gh attestation verify library-1.4.0.jar --repo OWNER/PROJECT --signer-repo davils-com/kotlin-workflow
gh attestation verify library-1.4.0.jar --repo OWNER/PROJECT --signer-repo davils-com/kotlin-workflow \
  --predicate-type https://in-toto.io/attestation/test-result/v0.1
```

## Why a verdict can be trusted

- Only jobs of a run can add an artifact to it, but every job of the run can, including the jobs
  that run the project's code: the runtime token of a runner lies within reach of code that runs
  on it. The lookup therefore trusts the artifact for nothing it can ask GitHub itself:
  - it takes runs of the same workflow file of the same repository only, pushed to `develop` or
    `main`, of the same commit, never a pull request, a fork, a tag or a manual run, and the
    verdict has to name that event and branch,
  - the artifact has to have been created while the job **Record the verdict** of that run ran,
    and that job has to have succeeded; that job starts only after every job of the check
    succeeded and holds no secret,
  - the jobs API has to report the check job of every runner the run asks for as successful, on
    the labels the run asks for, and the reproducible build when it asks for one; every check job
    of the run has to have finished, and none may have failed in its latest attempt, so a re-run
    that failed withdraws the verdict,
  - a failed check of the same commit in any such run contradicts every verdict,
  - the fingerprint, which covers the commit, the commit of kotlin-workflow and every option of
    the check, is part of the artifact's name and of its content, and both have to match,
  - what it hands on to the release, and so to the attestation, is rebuilt from what it checked;
    nothing of the artifact beyond the checked values reaches a summary, a release or an
    attestation.
- Anything it cannot establish, from an error of the API to an incomplete list, it treats as no
  verdict: the check runs in the run itself.
- What a tag changes for the build is not covered by a verdict of `develop`, so the tag tasks run
  on every tag. Only those tasks see the version of the tag before a reused check publishes it;
  see [One check per commit](Workflows.md#one-check-per-commit).

The attestation is signed by the workflow that ran the build. That is this repository, so
`--signer-repo` names it.

## Why CI never trusts a local build

Kreate's local development mode publishes unsigned builds with the version
`X.Y.Z-local-SNAPSHOT` into a repository on the developer's machine, and a project commits one
trust rule into `gradle/verification-metadata.xml` so that Gradle accepts them there without a
signature. In CI no such build exists. If the rule held there, a remote that served an unsigned
`-local-SNAPSHOT` would be trusted on every path Kreate cannot keep such versions from: the build
script dependencies of a settings script, detached configurations, a build without Kreate's
settings plugin.

So the setup of every job removes the rule by its exact text before Gradle can run, and then
refuses any `<trust>` entry it cannot prove keeps every local build out, evaluated like Gradle
evaluates it: a variant would survive the removal, so it is refused instead of trusted. The file
without the rule has to read exactly as before apart from the rule's entries, so that removing
text cannot bring hidden entries to light. It refuses files that are not UTF-8, not XML 1.0, or
declare a DOCTYPE or contain a processing instruction, and a `gradle.properties` of
the build or of the Gradle user home that switches dependency verification off; the plan refuses
the same in the configuration's arguments and variables. The step has no switch, and the
configuration cannot turn it off. See
[The trust rule for local builds](Workflows.md#the-trust-rule-for-local-builds).

What kotlin-workflow checks is narrow. Every `<trust>` entry in the verification metadata files
the setup finds is either the exact rule, which is removed, or provably closed to artifacts of
`com.davils` with a `-local-SNAPSHOT` version; and the arguments and variables of the
configuration, and the `gradle.properties` files the setup reads, keep dependency verification
strict. Nothing beyond that is checked. A build script, an init script, a plugin or a file the
setup does not read can still weaken verification, and a project that deletes its verification
metadata, or never had any, builds without dependency verification; these workflows accept that.
That every other `com.davils` artifact is verified by its signature is the policy Kreate enforces
for the builds that adopt it, through the verification metadata the project commits; it is not
something these workflows check.

The one job that rewrites the file, the regeneration of the checksums for Dependabot, puts the
committed file back right before Gradle writes the metadata, so that the rule is not deleted from
the repository. It puts back only the files the setup changed, and fails when one of them changed
since in a way Gradle does not write anew. That invocation accepts whatever it resolves anyway,
holds no secret and may not write; what it produces is a patch of lock files and verification
metadata, and the pipeline of the repaired commit removes the rule again and verifies.

## How the workflows are written

- `permissions: {}` at the top of every workflow, and per job only what it needs.
- Every action is pinned to a full commit SHA with its version in a comment.
  `scripts/check-pins.sh` enforces it, and that one action has one commit everywhere.
- Values that come from an event or from a configuration reach a script through `env`, never as
  an expression inside `run`.
- References inside this repository use `$/`, which GitHub resolves to the commit that is
  running. A project that pins one commit of `pipeline.yml` runs every workflow, action and
  script at that commit.
- Checkouts do not persist their credentials.
- The workflows do not offer step-security/harden-runner. It sets itself up before the first step
  of a job, whatever the condition of its own step says, so a shared workflow could not switch it
  off for the projects that do not want it. A project that wants it calls the stages from a job
  of its own.

## Reporting a problem

See [SECURITY.md](https://github.com/davils-com/kotlin-workflow/blob/main/SECURITY.md).
