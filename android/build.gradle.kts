import java.io.File
import java.util.Properties

allprojects {
    repositories {
        google()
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
val androidSemverComparator = Comparator<String> { a, b ->
    val aParts = a.substringBefore('-').split('.').map { it.toLongOrNull() ?: 0L }
    val bParts = b.substringBefore('-').split('.').map { it.toLongOrNull() ?: 0L }
    val maxLen = maxOf(aParts.size, bParts.size)
    for (i in 0 until maxLen) {
        val diff = aParts.getOrElse(i) { 0L }.compareTo(bParts.getOrElse(i) { 0L })
        if (diff != 0) return@Comparator diff
    }
    val aHasPre = a.contains('-')
    val bHasPre = b.contains('-')
    if (aHasPre != bHasPre) return@Comparator if (aHasPre) -1 else 1
    if (aHasPre) a.substringAfter('-').compareTo(b.substringAfter('-')) else a.compareTo(b)
}

fun resolveInstalledAndroidNdks(): List<String> {
    val propsFile = rootProject.file("local.properties")
    val props = Properties()
    if (propsFile.exists()) {
        propsFile.inputStream().use { props.load(it) }
    }
    val sdkPath = System.getenv("ANDROID_HOME")
        ?: System.getenv("ANDROID_SDK_ROOT")
        ?: props.getProperty("sdk.dir")
    return sdkPath
        ?.let {
            File(it, "ndk")
                .listFiles()
                ?.filter { d -> d.isDirectory && File(d, "source.properties").exists() }
                ?.map { d -> d.name }
                ?.sortedWith(androidSemverComparator)
        }
        .orEmpty()
}

val installedAndroidNdks: List<String> by lazy { resolveInstalledAndroidNdks() }

subprojects {
    if (name != "app") {
        afterEvaluate {
            val androidExt = extensions.findByName("android")
            if (androidExt != null && installedAndroidNdks.isNotEmpty()) {
                val getNdk = androidExt.javaClass.methods.firstOrNull {
                    it.name == "getNdkVersion" && it.parameterCount == 0
                }
                val setNdk = androidExt.javaClass.methods.firstOrNull {
                    it.name == "setNdkVersion" && it.parameterCount == 1
                }
                val currentNdk = getNdk?.invoke(androidExt) as? String
                if (currentNdk == null || !installedAndroidNdks.contains(currentNdk)) {
                    setNdk?.invoke(androidExt, installedAndroidNdks.last())
                }
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
