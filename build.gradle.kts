plugins {
    // 根脚本只声明「这些 plugin 存在、版本从 version catalog 取」，不在根应用（apply false）：
    // 各模块自己 alias(...)，`:core`/`:pdfbox`/`:cli` 保持纯 Kotlin/JVM，只有 `:app` 用 AGP。
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.kotlin.android) apply false
    alias(libs.plugins.kotlin.compose) apply false
}
