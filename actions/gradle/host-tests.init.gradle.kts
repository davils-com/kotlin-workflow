import org.gradle.api.tasks.testing.AbstractTestTask
import org.gradle.api.tasks.testing.Test

// Adds kotlinWorkflowHostTests to every project: the tests this runner alone adds to what the
// primary leg checks. These are the JVM tests and the Kotlin/Native tests of the runner's own
// platform. Kotlin/Native tests of other platforms are left out, so their test binaries are not
// linked: Kotlin skips such a test, but only after its binary was linked. JS and Wasm tests, which
// run the same on every runner, are left to the primary leg.
val hostTargets: List<String> = run {
    val os = System.getProperty("os.name").lowercase()
    val arm = System.getProperty("os.arch").lowercase().let { it == "aarch64" || it == "arm64" }
    when {
        os.startsWith("mac") ->
            if (arm) listOf("macosArm64", "iosSimulatorArm64", "tvosSimulatorArm64", "watchosSimulatorArm64")
            else listOf("macosX64", "iosX64", "tvosX64", "watchosX64")
        os.startsWith("windows") -> listOf("mingwX64")
        else -> listOf(if (arm) "linuxArm64" else "linuxX64")
    }
}

allprojects {
    val nativeTests = tasks.withType(AbstractTestTask::class.java).named { name ->
        hostTargets.any { target -> name.startsWith(target) && name.endsWith("Test") }
    }
    tasks.register("kotlinWorkflowHostTests") {
        group = "verification"
        description = "Runs the JVM tests and the native tests of this host."
        dependsOn(tasks.withType(Test::class.java))
        dependsOn(nativeTests)
    }
}
