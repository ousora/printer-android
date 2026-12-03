package com.networkprint.core

import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * S1-P0 的骨架测试（brief §3：`:core` 只允许骨架 + 一个空测试）。
 *
 * 它只证明两件事：`:core` 能被 Gradle 编进测试任务、且构建用的 JDK 满足
 * implementation-plan.md §1.1 的 JDK 21 要求。真正的断言（7 条不变式 I1–I7
 * 与黄金用例 G1–G12 的数值比对）在 S2 落进这个目录，规格见 docs/layout-spec.md §11。
 */
class SkeletonTest {

    @Test
    fun `构建 JDK 不低于 21`() {
        val spec = System.getProperty("java.specification.version")
        assertTrue(spec.toDouble() >= 21.0, "需要 JDK 21（当前 $spec）")
    }
}
