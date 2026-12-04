// :core —— 纯 Kotlin JVM：版面模型、求解器、页序、约束（零 PDF 依赖、零 Android 依赖）。
// S2-P0 交付 LayoutEngine + 黄金基准的纯 JVM 断言 runner（docs/briefs/S2-P0.md §6.1）。
// 跑哪些用例不在本文件里写：GoldenRunner 读 tests/golden/manifest.txt（唯一派生物，权威 = tools/gen_golden.sh 的 ^gen 行）。
plugins {
    alias(libs.plugins.kotlin.jvm)
}

dependencies {
    // 只有 test 侧的 JUnit（S1 已声明）。**main 侧零依赖**：brief §6.1 / §8 Q3 裁定
    // 语义门禁走无依赖的 main() runner，不把判据压在「JUnit artifact 恰好在这台机器的缓存里」。
    testImplementation(libs.junit.jupiter.api)
    testRuntimeOnly(libs.junit.jupiter.engine)
}

// 语义门禁的载体（brief §6.1）：`./gradlew :core:runGoldenRunner --args="--fixtures ... --golden ... --json ..."`
// 参数走 --args（命令行）而不是写死在这里：写死后 verify.sh 就无法把目录指到 tmp/ 的隔离副本。
// outputs.upToDateWhen { false }：同 :core:test 的理由（workflow.md §9.y「缓存假绿」）——
// verify.sh 另外传 --rerun-tasks，并在日志里要求一条非 UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED 的执行行。
tasks.register<JavaExec>("runGoldenRunner") {
    group = "verification"
    description = "黄金基准的纯 JVM 断言 runner（用例清单读 tests/golden/manifest.txt；S2-P0 的主判据，无测试框架依赖）"
    mainClass.set("com.networkprint.core.GoldenRunnerKt")
    // S2-P1a A-8（brief §2）：gate harness 住在 test 源集 —— `:core` 的 main 只剩模型与引擎，
    // `core_purity` 才能真的断言「main 零 I/O」。JavaExec 可以用 test 的 runtimeClasspath：
    // test 编译单元是 main 的 associated compilation，所以 harness 仍能看到 main 的 internal 成员。
    classpath = sourceSets["test"].runtimeClasspath
    // JavaExec 的默认 workingDir 是 **模块目录**（core/），而 --args 里的路径是仓库相对路径
    // （brief §6.1 的命令就是在仓库根跑的）；不钉这一条，runner 会去 core/tests/fixtures 找文件。
    workingDir = rootDir
    outputs.upToDateWhen { false }
}

tasks.test {
    useJUnitPlatform()
    // docs/workflow.md §9.y「构建缓存假绿」：默认情况下第二次跑同一个 test 任务会变
    // UP-TO-DATE，报告里的「绿」其实来自上一轮的产物而不是本次执行。关掉 up-to-date
    // 判定，`:core:test` 每次都被真执行（tools/verify.sh 另外传 --rerun-tasks 双保险）。
    outputs.upToDateWhen { false }
}
