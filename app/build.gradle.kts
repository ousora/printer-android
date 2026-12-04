import java.util.Properties

// :app —— Android 壳（implementation-plan §2、S3-P2a brief §2 D-1/D-2）。
// 版面几何只有 :core 一份（plan()）；PDF 读写在设备侧另有一份 com.tom_roush.* 的 loader/imposer
// （宿主 2026-12-06 裁定 B1 路线 2，实测依据见 tmp/reports/S3-P2a.impl.md §1：pdfbox-android 的
// 978 个类全在 com.tom_roush.*，org/apache 前缀 0 个 ⇒ 与 :pdfbox 不可能共用同一份源码；桌面
// pdfbox 2.0.31 能 dex 但 importPageAsForm 调 java.awt.geom.AffineTransform，设备运行时里没这个类）。
// 两条判据守着这份镜像与 :pdfbox 不分歧：判据 5（plan.json 逐字段 1e-6）+ 判据 6（Form 无 /Matrix、
// /BBox = 源页 MediaBox）。
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

// Release 签名凭据：只在 local.properties 里（不入库）。放顶层是为了避开 `android { }` 作用域里
// `java` 解析成 Java 插件扩展的问题（`java.util.Properties` 在块内会 Unresolved reference）。
val signingProps = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.isFile) f.inputStream().use { load(it) }
}

android {
    namespace = "com.networkprint.app"

    // brief §7 H3：装好的平台是 platforms/android-37.1（没有 android-37）。
    // AGP 8.13 把 minor API level 拆成两个属性（com.android.build.api.dsl.CommonExtension：
    // setCompileSdk(Integer) + setCompileSdkMinor(Integer)）⇒ 37 + minor 1 = 用 android-37.1。
    compileSdk = 37
    compileSdkMinor = 1

    defaultConfig {
        applicationId = "com.networkprint.app"
        minSdk = 24                 // implementation-plan §1.1（pdfbox-android 要 19+、Compose 要 21+）
        targetSdk = 36              // 同上（targetSdk 是运行时行为开关，与 compileSdk 不同轴）
        versionCode = 2
        versionName = "1.0"
    }

    signingConfigs {
        if (signingProps.getProperty("NP_RELEASE_STORE_FILE") != null) {
            create("release") {
                storeFile = file(signingProps.getProperty("NP_RELEASE_STORE_FILE"))
                storePassword = signingProps.getProperty("NP_RELEASE_STORE_PASSWORD")
                keyAlias = signingProps.getProperty("NP_RELEASE_KEY_ALIAS")
                keyPassword = signingProps.getProperty("NP_RELEASE_KEY_PASSWORD")
            }
        }
    }

    buildFeatures {
        buildConfig = true          // AGP 8 起默认关闭；D-3/H2 的 `if (BuildConfig.DEBUG)` 要它
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    // Kotlin 2.4 把 kotlinOptions{} 里写 jvmTarget 变成 error（迁到 compilerOptions DSL）。
    // jvmTarget 必须与 compileOptions.targetCompatibility 一致，否则 AGP 8 当场报错。
    kotlin {
        compilerOptions {
            jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11
        }
    }

    buildTypes {
        // 侧载用：不 minify。R8 与 PDFBox 的反射面（字体/资源）在 P2a 没有验过，不引入这个变量。
        getByName("release") {
            isMinifyEnabled = false
            // 只在签名凭据齐备时挂上；否则保持未签名（见上面 signingConfigs 的注释）。
            signingConfig = signingConfigs.findByName("release")
        }
    }

    packaging {
        // pdfbox-android 依赖的三个 BouncyCastle jar 各带一份 META-INF/DEPENDENCIES/LICENSE ⇒ mergeJavaRes 冲突。
        // 这些是许可证/依赖清单元数据，不是运行时代码；APK 里留一份就够（判据 6 读的是 PDF 字节，不是这些）。
        resources {
            excludes += setOf(
                "META-INF/DEPENDENCIES",
                "META-INF/LICENSE",
                "META-INF/LICENSE.txt",
                "META-INF/NOTICE",
                "META-INF/NOTICE.txt",
                "META-INF/INDEX.LIST",
            )
        }
    }
}

dependencies {
    implementation(project(":core"))
    // 不 implementation(project(":pdfbox"))：那份源码 import org.apache.pdfbox.*，在 Android 运行时里跑不通
    // （LayerUtility.importPageAsForm 无条件调 java.awt.geom.AffineTransform，设备核心库里没有 java.awt）。
    // 设备侧的 PDF 管道 = app 里的 pdf/AppPdfLoader.kt + pdf/AppPdfImposer.kt（宿主裁定 B1 路线 2），用这一份：
    implementation(libs.pdfbox.android)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.activity.compose)
}
