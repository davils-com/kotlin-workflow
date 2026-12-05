# Local trust fixture

The verification metadata of a Davils library, with the trust rule for local builds of Kreate in
`<trusted-artifacts>`. It is no Gradle build. Every job of `self-test.yml` that sets up Gradle walks
the whole checkout and removes the rule from this file before Gradle runs; the job Tag tasks on
the fixture checks that it did.
