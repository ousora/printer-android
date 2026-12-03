// :cli —— 桌面端到端验证入口（implementation-plan §2）。
// S1-P0 只有模块骨架：没有源码，也不引入 PDFBox；S2 才加
// 桌面 pdfbox 2.0.27 + `nupcli` 命令行与黄金用例比对。
plugins {
    alias(libs.plugins.kotlin.jvm)
}

dependencies {
    implementation(project(":core"))
}
