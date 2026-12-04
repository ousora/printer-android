// :cli —— 桌面端到端验证入口（implementation-plan §2）。
// S2-P1b：真源码（Main.kt）+ :core 的 plan() + :pdfbox 的 loader/imposer。
// `application` 只为 brief §1 的可演示入口 `./gradlew :cli:installDist` → cli/build/install/nupcli/bin/nupcli。
plugins {
    alias(libs.plugins.kotlin.jvm)
    application
}

dependencies {
    implementation(project(":core"))
    implementation(project(":pdfbox"))
    // 不在这里写 repositories {}：仓库只在 settings.gradle.kts 的 dependencyResolutionManagement 声明。
}

application {
    applicationName = "nupcli"
    mainClass.set("com.networkprint.cli.MainKt")
}
