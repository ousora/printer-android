// :pdfbox —— loader + imposer（implementation-plan §2、S2-P1b 裁定 H5/H10）。
// **Kotlin/JVM 模块**，不是 com.android.library，也不是 kotlin.srcDir 拼源集：判据 pdfbox_module 要能单独问
// 「这个模块能不能编译」。`:app` 将来 `implementation(project(":pdfbox"))` 消费同一份源码，因此
// main 里不许出现 java.awt / javax.imageio（PDFBox 桌面版 2.0.x 与 PdfBox-Android 同源，见 §1.2）。
plugins {
    alias(libs.plugins.kotlin.jvm)
}

dependencies {
    implementation(project(":core"))
    // 版本只写 libs.pdfbox：字面量唯一来源是 gradle/libs.versions.toml（brief §6 #3「不写死字符串」）。
    implementation(libs.pdfbox)
}
