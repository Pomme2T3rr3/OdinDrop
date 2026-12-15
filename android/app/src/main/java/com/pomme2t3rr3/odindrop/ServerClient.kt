package com.pomme2t3rr3.odindrop

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.BufferedReader
import java.io.File
import java.io.FileInputStream
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.Socket
import java.util.Locale

/**
 * Client HTTP minimal pour la page "Recuperer" : interroge et pilote un serveur
 * OdinDrop (sur une console ou un PC) depuis l'app elle-meme.
 *
 *   GET  /info            -> Info(ip, port, dest, free, files, running)
 *   GET  /files           -> List<RemoteEntry>
 *   POST /upload/<nom>    -> envoie un tar (streaming) vers l'hote distant
 */
class ServerClient(val ip: String, val port: Int) {

    /** delai de connexion/lecture en ms (court pour le balayage du reseau) */
    @Volatile var timeoutMs: Int = 5000

    data class Info(val ip: String, val port: Int, val dest: String, val free: Long, val files: Int, val running: Boolean)
    data class RemoteEntry(val name: String, val size: Long, val count: Int, val dir: Boolean, val kind: String = "")

    private fun get(path: String): String {
        Socket(ip, port).use { s ->
            if (!s.isConnected) s.connect(java.net.InetSocketAddress(ip, port), timeoutMs)
            s.soTimeout = timeoutMs
            val out = BufferedOutputStream(s.getOutputStream())
            out.write("GET $path HTTP/1.1\r\nHost: $ip:$port\r\nConnection: close\r\n\r\n".toByteArray(Charsets.US_ASCII))
            out.flush()
            val reader = BufferedReader(InputStreamReader(s.getInputStream(), Charsets.UTF_8))
            var line = reader.readLine() ?: return ""
            // saute les en-tetes
            while (true) { val h = reader.readLine() ?: break; if (h.isEmpty()) break }
            val sb = StringBuilder()
            while (true) { val l = reader.readLine() ?: break; sb.append(l).append('\n') }
            return sb.toString()
        }
    }

    fun ping(): Info? = try {
        val json = get("/info")
        val f = { key: String -> Regex("\"$key\"\\s*:\\s*\"?([^\",}]+)\"?").find(json)?.groupValues?.get(1) ?: "" }
        Info(f("ip"), f("port").toIntOrNull() ?: port, f("dest"), f("free").toLongOrNull() ?: 0L, f("files").toIntOrNull() ?: 0, f("running") == "true")
    } catch (_: Exception) { null }

    fun files(): List<RemoteEntry> {
        val json = get("/files")
        val list = ArrayList<RemoteEntry>()
        // JSON tolerant : espaces apres ':' et ':' variables selon le serveur (app Android ou serveur PC Python)
        val re = Regex("\\{\\s*\"name\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"\\s*,\\s*\"size\"\\s*:\\s*(\\d+)\\s*,\\s*\"count\"\\s*:\\s*(\\d+)\\s*,\\s*\"dir\"\\s*:\\s*(true|false)(?:\\s*,\\s*\"kind\"\\s*:\\s*\"([^\"]*)\")?\\s*\\}")
        for (m in re.findAll(json)) {
            val k = if (m.groupValues.size > 5) m.groupValues[5] else ""
            list.add(RemoteEntry(m.groupValues[1].replace("\\\"", "\"").replace("\\\\", "\\"), m.groupValues[2].toLong(), m.groupValues[3].toInt(), m.groupValues[4] == "true", k))
        }
        return list
    }

    /** Envoie un fichier .tar deja construit (streaming, pas de copie memoire). */
    fun uploadTar(file: File, remoteName: String): Pair<Boolean, Long> {
        val total = file.length()
        Socket(ip, port).use { s ->
            s.soTimeout = 0
            val out = BufferedOutputStream(s.getOutputStream(), 65536)
            out.write(("POST /upload/$remoteName HTTP/1.1\r\nHost: $ip:$port\r\nContent-Type: application/x-tar\r\nContent-Length: $total\r\nConnection: close\r\n\r\n").toByteArray(Charsets.US_ASCII))
            out.flush()
            FileInputStream(file).use { fin ->
                val buf = ByteArray(65536)
                while (true) { val r = fin.read(buf); if (r < 0) break; out.write(buf, 0, r) }
            }
            out.flush()
            // reponse
            val reader = BufferedReader(InputStreamReader(s.getInputStream(), Charsets.UTF_8))
            reader.readLine()
            var body = ""
            while (true) { val l = reader.readLine() ?: break; body += l + "\n" }
            return (body.contains("\"ok\":true")) to total
        }
    }
}