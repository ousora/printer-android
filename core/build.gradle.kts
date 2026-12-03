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
    // docs/workflow.md §9.y「构建缓存假绿」：默认情况下第二次跑同一个 test 任务会变
    // UP-TO-DATE，报告里的「绿」其实来自上一轮的产物而不是本次执行。关掉 up-to-date
    // 判定，`:core:test` 每次都被真执行（tools/verify.sh 另外传 --rerun-tasks 双保险）。
    outputs.upToDateWhen { false }
}
