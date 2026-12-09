import org.gradle.api.publish.PublishingExtension

// Adds the repository KwStaging, a directory of the runner, to every project that publishes with
// maven-publish. A staged release publishes into it, signed, without the repository token in
// scope; upload-staged.sh then takes every file up to the repository on its own.
//
// -PkotlinWorkflow.stagingDirectory names the directory. Without it the script adds nothing.
allprojects {
    val directory = providers.gradleProperty("kotlinWorkflow.stagingDirectory")
    plugins.withId("maven-publish") {
        if (directory.isPresent) {
            extensions.configure(PublishingExtension::class.java) {
                repositories.maven {
                    name = "KwStaging"
                    url = uri(directory.get())
                }
            }
        }
    }
}
