// NetworkPrint —— 模块划分见 docs/implementation-plan.md §2
// :core  纯 Kotlin JVM（版面模型/求解器/页序，零 PDF 依赖、零 Android 依赖）
// :cli   JVM（:core + 桌面 PDFBox，Linux 上端到端验证）—— PDFBox 依赖在 S2 才引入
rootProject.name = "networkprint"

include(":core")
include(":cli")
