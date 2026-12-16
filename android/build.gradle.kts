allprojects {
    repositories {
        google()
        // Canonical Maven Central host. `mavenCentral()` resolves through
        // repo.maven.apache.org, which rate-limits shared CI IPs with HTTP 429; repo1
        // serves the same artifacts on a host that does not share that limiter.
        maven("https://repo1.maven.org/maven2")
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
