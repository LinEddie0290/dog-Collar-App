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
// 第三方插件（amap_map）把 compileSdk 写死成 35，而 androidx.core 1.19（flutter_local_notifications 用到）要求 37 以上 → 插件统一用 37 编译。
// 必须放在 evaluationDependsOn(":app") 之前（之后 :app 已经评估完，不能再注册 afterEvaluate）。
subprojects {
    afterEvaluate {
        val android = extensions.findByName("android")
        if (project.name != "app" && android is com.android.build.gradle.BaseExtension) {
            android.compileSdkVersion(37)
            // 有的插件（tflite_flutter）Java 是 11、Kotlin 跟着 JDK 变成 25 → 不一致就编译失败。插件的 Java・Kotlin 都和 App 一样用 17。
            android.compileOptions.sourceCompatibility = JavaVersion.VERSION_17
            android.compileOptions.targetCompatibility = JavaVersion.VERSION_17
            tasks.withType(org.jetbrains.kotlin.gradle.tasks.KotlinJvmCompile::class.java).configureEach {
                compilerOptions.jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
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
