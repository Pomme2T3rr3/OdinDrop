package com.pomme2t3rr3.odindrop

import java.io.ByteArrayInputStream
import java.io.File
import java.nio.charset.StandardCharsets

/**
 * Auto-test de l'extracteur tar, execute par l'Activity avant de demarrer
 * (sans instrumentation : aucun emulateur necessaire).
 */
class TarSelfTest {
    companion object {
        fun run(destRoot: File): String {
            val work = File(destRoot, "_selftest")
            work.deleteRecursively()
            work.mkdirs()
            try {
                val tar = buildTar(mapOf(
                    "Zelda BOTW/romfs/data.txt" to "hello romfs".toByteArray(StandardCharsets.UTF_8),
                    "Zelda BOTW/romfs/sub/empty.bin" to ByteArray(0),
                    "Zelda BOTW/a.pak" to ByteArray(5000) { (it % 251).toByte() }
                ))
                val out = File(work, "out"); out.mkdirs()
                val written = TarExtractor(ByteArrayInputStream(tar), out).extract()
                val f1 = File(out, "Zelda BOTW/romfs/data.txt")
                val f2 = File(out, "Zelda BOTW/romfs/sub/empty.bin")
                val f3 = File(out, "Zelda BOTW/a.pak")
                val ok = f1.isFile && f1.readText() == "hello romfs" &&
                    f2.isFile && f2.length() == 0L &&
                    f3.isFile && f3.length() == 5000L && f3.readBytes()[300] == (300 % 251).toByte()
                val msg = if (ok) "SELFTEST OK ($written octets)" else "SELFTEST ECHEC (f1=${f1.isFile} f2=${f2.isFile} f3=${f3.isFile} written=$written)"
                work.deleteRecursively()
                return msg
            } catch (e: Exception) {
                work.deleteRecursively()
                return "SELFTEST EXCEPTION: ${e.message}"
            }
        }

        /** Construit une archive tar ustar en memoire (entetes + donnees + padding). */
        fun buildTar(entries: Map<String, ByteArray>): ByteArray {
            val out = java.io.ByteArrayOutputStream()
            for ((name, data) in entries) {
                val h = ByteArray(512)
                put(h, 0, name.toByteArray(StandardCharsets.UTF_8), 100)
                put(h, 100, "0000644\u0000".toByteArray(), 8)          // mode
                put(h, 108, "0000000\u0000".toByteArray(), 8)          // uid
                put(h, 116, "0000000\u0000".toByteArray(), 8)          // gid
                put(h, 124, "%011o\u0000".format(java.util.Locale.ROOT, data.size).toByteArray(), 12)
                put(h, 136, "00000000000\u0000".toByteArray(), 12)     // mtime
                for (i in 148 until 156) h[i] = ' '.code.toByte()       // checksum = espaces
                h[156] = '0'.code.toByte()                              // fichier regulier
                put(h, 257, "ustar\u0000".toByteArray(), 6)
                put(h, 263, "00".toByteArray(), 2)
                var sum = 0
                for (b in h) sum += b.toInt() and 0xFF
                put(h, 148, "%06o\u0000 ".format(java.util.Locale.ROOT, sum).toByteArray(), 8)
                out.write(h)
                out.write(data)
                val pad = (512 - (data.size % 512)) % 512
                if (pad > 0) out.write(ByteArray(pad))
            }
            out.write(ByteArray(1024))
            return out.toByteArray()
        }

        private fun put(h: ByteArray, off: Int, src: ByteArray, max: Int) {
            val n = minOf(src.size, max)
            for (i in 0 until n) h[off + i] = src[i]
        }
    }
}
