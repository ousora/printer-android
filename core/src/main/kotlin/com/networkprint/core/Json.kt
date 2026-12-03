package com.networkprint.core

/**
 * 极简 JSON 读 / 写。
 *
 * 为什么自己写：brief §3 与 §6.1 规定 S2-P0 的**语义门禁不许依赖任何额外 artifact**（连测试框架都不许），
 * 而 runner 必须在 `java -cp` / 裸 PATH 下可跑。JDK 里没有 JSON 解析器，所以这一层只有百来行。
 * 只支持基准 / fixture 用到的子集：object / array / string / number / true / false / null。
 */
object Json {

    private class Parser(private val s: String) {
        private var i = 0

        private fun skipWs() {
            while (i < s.length && s[i].whitespace()) i++
        }

        private fun expect(ch: Char) {
            skipWs()
            if (i >= s.length || s[i] != ch) fail("期望 '$ch'")
            i++
        }

        private fun fail(msg: String): Nothing = throw IllegalArgumentException("JSON 解析失败 @${i}: $msg")

        private fun Char.whitespace(): Boolean = this == ' ' || this == '\t' || this == '\n' || this == '\r'

        fun value(): Any? {
            skipWs()
            if (i >= s.length) fail("输入结束")
            return when (s[i]) {
                '{' -> obj()
                '[' -> arr()
                '"' -> str()
                't' -> literal("true", true)
                'f' -> literal("false", false)
                'n' -> literal("null", null)
                else -> number()
            }
        }

        private fun literal(text: String, out: Any?): Any? {
            if (!s.startsWith(text, i)) fail("不认识的字面量")
            i += text.length
            return out
        }

        private fun obj(): Map<String, Any?> {
            expect('{')
            val out = LinkedHashMap<String, Any?>()
            skipWs()
            if (i < s.length && s[i] == '}') { i++; return out }
            while (true) {
                val key = str()
                expect(':')
                out[key] = value()
                skipWs()
                if (i < s.length && s[i] == ',') { i++; continue }
                expect('}')
                return out
            }
        }

        private fun arr(): List<Any?> {
            expect('[')
            val out = ArrayList<Any?>()
            skipWs()
            if (i < s.length && s[i] == ']') { i++; return out }
            while (true) {
                out += value()
                skipWs()
                if (i < s.length && s[i] == ',') { i++; continue }
                expect(']')
                return out
            }
        }

        private fun str(): String {
            expect('"')
            val sb = StringBuilder()
            while (i < s.length && s[i] != '"') {
                val c = s[i++]
                if (c != '\\') { sb.append(c); continue }
                when (val e = s[i++]) {
                    '"' -> sb.append('"')
                    '\\' -> sb.append('\\')
                    '/' -> sb.append('/')
                    'b' -> sb.append('\b')
                    'f' -> sb.append('\u000C')
                    'n' -> sb.append('\n')
                    'r' -> sb.append('\r')
                    't' -> sb.append('\t')
                    'u' -> {
                        if (i + 4 > s.length) fail("\\u 截断")
                        sb.append(s.substring(i, i + 4).toInt(16).toChar())
                        i += 4
                    }
                    else -> fail("坏转义 \\$e")
                }
            }
            expect('"')
            return sb.toString()
        }

        private fun number(): Any? {
            val start = i
            if (i < s.length && (s[i] == '-' || s[i] == '+')) i++
            while (i < s.length && (s[i].isDigit() || s[i] == '.' || s[i] == 'e' || s[i] == 'E' ||
                    s[i] == '-' || s[i] == '+')) i++
            val text = s.substring(start, i)
            if (text.isEmpty()) fail("不是数值")
            // 整数字面量留 Long：slot / pageIndex 一类离散量要**精确相等**（brief §6.2）
            return if (text.any { it == '.' || it == 'e' || it == 'E' }) text.toDouble() else text.toLong()
        }
    }

    fun parse(text: String): Any? = Parser(text).value()

    fun write(value: Any?): String {
        val sb = StringBuilder()
        writeValue(sb, value)
        return sb.toString()
    }

    private fun writeValue(sb: StringBuilder, value: Any?) {
        when (value) {
            null -> sb.append("null")
            is Map<*, *> -> {
                sb.append('{')
                var n = 0
                for (e in value.entries) {
                    if (n > 0) sb.append(',')
                    writeString(sb, e.key.toString())
                    sb.append(':')
                    writeValue(sb, e.value)
                    n++
                }
                sb.append('}')
            }
            is List<*> -> {
                sb.append('[')
                value.forEachIndexed { n, v ->
                    if (n > 0) sb.append(',')
                    writeValue(sb, v)
                }
                sb.append(']')
            }
            is String -> writeString(sb, value)
            is Boolean -> sb.append(value.toString())
            is Double -> sb.append(if (value.isNaN() || value.isInfinite()) "null" else value.toString())
            is Float -> sb.append(value.toDouble().toString())
            is Number -> sb.append(value.toString())
            else -> writeString(sb, value.toString())
        }
    }

    private fun writeString(sb: StringBuilder, s: String) {
        sb.append('"')
        for (c in s) {
            when (c) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (c < ' ') sb.append("\\u").append(String.format("%04x", c.code)) else sb.append(c)
            }
        }
        sb.append('"')
    }
}

/** 取字段：缺字段就是契约破裂，直接抛，不许静默默认值。 */
fun Map<String, Any?>.req(key: String): Any? = if (containsKey(key)) get(key) else throw IllegalArgumentException("缺字段 $key")

@Suppress("UNCHECKED_CAST")
fun Any?.asMap(): Map<String, Any?> {
    val src = this as? Map<Any?, Any?>
        ?: throw IllegalArgumentException("期望 object，实到 ${this?.javaClass?.simpleName}")
    val out = LinkedHashMap<String, Any?>()
    for (k in src.keys) out[k.toString()] = src[k]
    return out
}

fun Any?.asList(): List<Any?> = this as? List<*> ?: throw IllegalArgumentException("期望 array")

fun Any?.asString(): String = this as? String ?: throw IllegalArgumentException("期望 string，实到 $this")

fun Any?.asBool(): Boolean = this as? Boolean ?: throw IllegalArgumentException("期望 bool，实到 $this")

fun Any?.asDouble(): Double = when (this) {
    is Double -> this
    is Long -> this.toDouble()
    is Int -> this.toDouble()
    else -> throw IllegalArgumentException("期望 number，实到 $this")
}

fun Any?.asInt(): Int = when (this) {
    is Long -> toInt()
    is Int -> this
    // JSON 里写成了 4.0 也算整数，但有小数部分就是契约破裂
    is Double -> if (this == this.toLong().toDouble()) this.toLong().toInt() else throw IllegalArgumentException("期望整数，实到 $this")
    else -> throw IllegalArgumentException("期望整数，实到 $this")
}
