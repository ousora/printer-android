// :core —— 纯 Kotlin JVM：版面模型、求解器、页序、约束（零 PDF 依赖、零 Android 依赖）。
// S1-P0 只到骨架 + 一个测试；LayoutEngine 的实现与 G1–G12 数值断言是 S2 的交付物。
plugins {
    alias(libs.plugins.kotlin.jvm)
}

dependencies {
    testImplementation(libs.junit.jupiter.api)
    testRuntimeOnly(libs.junit.jupiter.engine)
}

tasks.test {
    useJUnitPlatform()
}
