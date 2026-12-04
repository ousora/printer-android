// NetworkPrint —— 模块划分见 docs/implementation-plan.md §2
// :core  纯 Kotlin JVM（版面模型/求解器/页序，零 PDF 依赖、零 Android 依赖）
// :cli   JVM（:core + 桌面 PDFBox，Linux 上端到端验证）—— PDFBox 依赖在 S2 才引入
rootProject.name = "networkprint"

include(":core")
include(":pdfbox")      // S2-P1b（brief §4）：loader + imposer，`:cli` 与将来的 `:app` 共用同一份源码
include(":cli")
include(":app")         // S3-P2a（brief §2 D-1）：Android 壳（Compose 单 Activity），消费同一份 :core/:pdfbox

// plugin 的**解析仓库**与依赖的**解析仓库**是两套声明（Gradle 的两个独立渠道）：
// com.android.application 的 marker 只在 Google Maven 上（Central 与 plugins.gradle.org 都是 404），
// 而默认 pluginManagement 只有 gradlePluginPortal ⇒ 不加这一段，`:app` 连 plugin 都拉不到。
// 与下面 dependencyResolutionManagement 同一条纪律：仓库只写在 settings 这一处，模块里不写 repositories {}。
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

// 仓库只在这一处声明（implementation-plan.md §1.1「只用 wrapper + Maven Central」）。
// 各模块的 build.gradle.kts 不再写 repositories {}：模块多了以后，只要有一个模块自己声明仓库，
// 依赖来源就不再可审计（且 :app 将来要加 google() 时只能改这个文件，改一处比改 N 处好审查）。
// S3-P2a D-1：google() 加在这里（androidx/Compose 只在 Google Maven 上），仍然是「唯一声明处」。
dependencyResolutionManagement {
    repositories {
        mavenCentral()
        google()
    }
}
