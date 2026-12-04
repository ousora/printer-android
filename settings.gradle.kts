// NetworkPrint —— 模块划分见 docs/implementation-plan.md §2
// :core  纯 Kotlin JVM（版面模型/求解器/页序，零 PDF 依赖、零 Android 依赖）
// :cli   JVM（:core + 桌面 PDFBox，Linux 上端到端验证）—— PDFBox 依赖在 S2 才引入
rootProject.name = "networkprint"

include(":core")
include(":pdfbox")      // S2-P1b（brief §4）：loader + imposer，`:cli` 与将来的 `:app` 共用同一份源码
include(":cli")

// 仓库只在这一处声明（implementation-plan.md §1.1「只用 wrapper + Maven Central」）。
// 各模块的 build.gradle.kts 不再写 repositories {}：模块多了以后，只要有一个模块自己声明仓库，
// 依赖来源就不再可审计（且 :app 将来要加 google() 时只能改这个文件，改一处比改 N 处好审查）。
dependencyResolutionManagement {
    repositories {
        mavenCentral()
    }
}
