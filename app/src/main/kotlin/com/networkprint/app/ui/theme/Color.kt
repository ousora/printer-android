package com.networkprint.app.ui.theme

import androidx.compose.ui.graphics.Color

// S6-P5b：docs/ui-plan.md §3.1 的 token 表照抄（「纸 + 墨 + 一个强调色」，深色跟随系统）。
// background 与图标的纸面同一 token（ui-plan §2.3）；不启用 dynamicColor（品牌一致性 > 跟随壁纸）。

// —— Light ——
internal val LightPrimary = Color(0xFF2F6B62)
internal val LightOnPrimary = Color(0xFFFFFFFF)
internal val LightPrimaryContainer = Color(0xFFCFE5DF)
internal val LightBackground = Color(0xFFFBFAF8)
internal val LightSurface = Color(0xFFFFFFFF)
internal val LightSurfaceVariant = Color(0xFFEFECE7)
internal val LightOnSurface = Color(0xFF1C1B1A)
internal val LightOnSurfaceVariant = Color(0xFF5D5A57)
internal val LightOutline = Color(0xFFD6D1C9)
internal val LightError = Color(0xFFB3261E)

// —— Dark ——
internal val DarkPrimary = Color(0xFF8FBFB4)
internal val DarkOnPrimary = Color(0xFF10312C)
internal val DarkPrimaryContainer = Color(0xFF23433C)
internal val DarkBackground = Color(0xFF131413)
internal val DarkSurface = Color(0xFF1B1C1B)
internal val DarkSurfaceVariant = Color(0xFF2A2B2A)
internal val DarkOnSurface = Color(0xFFE8E6E1)
internal val DarkOnSurfaceVariant = Color(0xFFB9B5AE)
internal val DarkOutline = Color(0xFF4A4A47)
internal val DarkError = Color(0xFFF2B8B5)