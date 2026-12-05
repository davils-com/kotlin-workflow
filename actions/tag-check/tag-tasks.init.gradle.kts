// Registers kotlinWorkflowTagCheck in the root project. It depends on every task of every project
// of the build whose name -PkotlinWorkflow.tagTasks lists, comma separated, and prints the path of
// each one it found. A name that no project has is left out: the check of the tag would not have
// run it either.
val tagTasks = (gradle.startParameter.projectProperties["kotlinWorkflow.tagTasks"] ?: "")
    .split(',')
    .map { name -> name.trim() }
    .filter { name -> name.isNotEmpty() }
    .toSet()

gradle.rootProject {
    tasks.register("kotlinWorkflowTagCheck")
}

gradle.projectsEvaluated {
    val found = rootProject.allprojects.flatMap { project ->
        tagTasks.mapNotNull { name -> project.tasks.findByName(name)?.path }
    }.sorted()
    rootProject.tasks.named("kotlinWorkflowTagCheck") {
        dependsOn(found)
        doLast {
            found.forEach { path -> println("KW-TAG|$path") }
        }
    }
}
