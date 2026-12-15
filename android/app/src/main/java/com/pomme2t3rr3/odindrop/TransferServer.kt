package com.pomme2t3rr3.odindrop

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.StatFs
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Serveur HTTP minimal : recoit une archive .tar en flux (POST) et l'extrait
 * directement dans le dossier de destination (aucun fichier temporaire).
 *
 *   GET  /             -> page HTML de statut + liste des jeux presents
 *   GET  /info         -> JSON { ip, port, photos, fichiers, libre }
 *   POST /upload/<nom> -> corps = flux tar, extrait dans <dest>
 *
 * Le Serveur ne bloque jamais l'interface : tout tourne dans des threads.
 */
class TransferServer(
    private val context: Context,
    private val port: Int,
    private val destProvider: () -> File,
    private val onLog: (String) -> Unit,
    private val onFilesChanged: () -> Unit
) {
    private var socket: ServerSocket? = null
    private val pool = Executors.newCachedThreadPool()
    private val running = AtomicBoolean(false)
    val bytesTotal = AtomicLong(0)
    val filesTotal = AtomicLong(0)
    @Volatile var lastError: String? = null
    @Volatile var lastUpload: String? = null

    fun start(): Boolean {
        if (running.get()) return true
        return try {
            socket = ServerSocket(port).apply { reuseAddress = true }
            running.set(true)
            pool.submit { acceptLoop() }
            onLog("Serveur demarre sur le port $port")
            true
        } catch (e: Exception) {
            lastError = e.message
            onLog("Impossible de demarrer le serveur : ${e.message}")
            false
        }
    }

    fun stop() {
        running.set(false)
        try { socket?.close() } catch (_: Exception) {}
        socket = null
        onLog("Serveur arrete")
    }

    val isRunning: Boolean get() = running.get()

    private fun acceptLoop() {
        while (running.get()) {
            val s = try { socket?.accept() } catch (e: Exception) { null } ?: continue
            pool.submit { handle(s) }
        }
    }

    private fun handle(s: Socket) {
        try {
            s.soTimeout = 30_000
            val input = BufferedInputStream(s.getInputStream())
            val out = BufferedOutputStream(s.getOutputStream())
            val requestLine = readLine(input) ?: return
            val parts = requestLine.split(" ")
            if (parts.size < 2) { respond(out, 400, "Bad request"); return }
            val method = parts[0].uppercase(Locale.ROOT)
            val path = parts[1].substringBefore("?")
            val headers = HashMap<String, String>(8)
            while (true) {
                val line = readLine(input) ?: break
                if (line.isEmpty()) break
                val idx = line.indexOf(':')
                if (idx > 0) headers[line.substring(0, idx).trim().lowercase(Locale.ROOT)] = line.substring(idx + 1).trim()
            }
            when {
                method == "GET" && (path == "/" || path == "/index.html") -> respondHtml(out, indexHtml())
                method == "GET" && path == "/info" -> respondJson(out, infoJson())
                method == "GET" && path == "/files" -> respondJson(out, filesJson())
                method == "POST" && path.startsWith("/upload/") -> {
                    val name = java.net.URLDecoder.decode(path.removePrefix("/upload/"), "UTF-8")
                    val length = headers["content-length"]?.toLongOrNull() ?: -1L
                    onLog("Reception de $name (${if (length > 0) "${length / 1048576} Mo" else "flux"})...")
                    val started = System.currentTimeMillis()
                    val written = receiveTar(input, length)
                    val secs = ((System.currentTimeMillis() - started) / 1000.0).coerceAtLeast(0.001)
                    bytesTotal.addAndGet(written)
                    filesTotal.addAndGet(written)
                    lastUpload = name
                    onLog("Recu $name : ${written / 1048576} Mo en ${"%.1f".format(Locale.ROOT, secs)} s (${"%.1f".format(Locale.ROOT, written / 1048576.0 / secs)} Mo/s)")
                    respondJson(out, "{\"ok\":true,\"bytes\":$written}")
                    onFilesChanged()
                }
                else -> respond(out, 404, "Not found")
            }
        } catch (e: Exception) {
            lastError = e.message
            onLog("Erreur : ${e.message}")
        } finally {
            try { s.close() } catch (_: Exception) {}
        }
    }

    /** Lit le corps (flux tar) et ecrit chaque entree dans le dossier de destination. */
    private fun receiveTar(input: InputStream, length: Long): Long {
        val dest = destProvider().apply { mkdirs() }
        val tar = TarExtractor(input, dest)
        val bytes = tar.extract()
        return bytes
    }

    private fun readLine(input: InputStream): String? {
        val sb = StringBuilder()
        while (true) {
            val b = input.read()
            if (b < 0) return if (sb.isEmpty()) null else sb.toString()
            if (b == '\n'.code) return sb.toString().trimEnd('\r')
            sb.append(b.toChar())
            if (sb.length > 8192) return sb.toString()
        }
    }

    private fun respond(out: OutputStream, code: Int, body: String) {
        val b = body.toByteArray(Charsets.UTF_8)
        val head = "HTTP/1.1 $code ${statusText(code)}\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: ${b.size}\r\nConnection: close\r\n\r\n"
        out.write(head.toByteArray()); out.write(b); out.flush()
    }
    private fun respondJson(out: OutputStream, json: String) {
        val b = json.toByteArray(Charsets.UTF_8)
        val head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${b.size}\r\nConnection: close\r\n\r\n"
        out.write(head.toByteArray()); out.write(b); out.flush()
    }
    private fun respondHtml(out: OutputStream, html: String) {
        val b = html.toByteArray(Charsets.UTF_8)
        val head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: ${b.size}\r\nConnection: close\r\n\r\n"
        out.write(head.toByteArray()); out.write(b); out.flush()
    }
    private fun statusText(code: Int) = when (code) { 200 -> "OK"; 400 -> "Bad Request"; 404 -> "Not Found"; else -> "Error" }

    private fun infoJson(): String {
        val dest = destProvider()
        val free = try { StatFs(dest.absolutePath).availableBytes } catch (_: Exception) { 0L }
        val files = try { dest.list()?.size ?: 0 } catch (_: Exception) { 0 }
        return "{\"ip\":\"${ipAddress()}\",\"port\":$port,\"dest\":\"${jsonEscape(dest.absolutePath)}\",\"free\":$free,\"files\":$files,\"running\":${running.get()}}"
    }

    private fun filesJson(): String {
        val dest = destProvider()
        val list = try { dest.listFiles()?.sortedBy { it.name.lowercase() } ?: emptyList() } catch (_: Exception) { emptyList() }
        val sb = StringBuilder("[")
        list.forEachIndexed { i, f ->
            if (i > 0) sb.append(',')
            val size = if (f.isDirectory) dirSize(f) else f.length()
            val count = if (f.isDirectory) countFiles(f) else 1
            sb.append("{\"name\":\"${jsonEscape(f.name)}\",\"size\":$size,\"count\":$count,\"dir\":${f.isDirectory}}")
        }
        sb.append("]")
        return sb.toString()
    }

    private fun indexHtml(): String {
        val ip = ipAddress()
        val dest = destProvider()
        return """<!doctype html><html lang="fr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>OdinDrop</title>
<style>body{font-family:system-ui,sans-serif;background:#1d1927;color:#f1eef7;margin:0;padding:24px}
h1{font-size:22px}code{background:#2f2940;padding:4px 8px;border-radius:6px}
.card{background:#2a2537;border:1px solid #443c59;border-radius:14px;padding:16px;margin:14px 0;max-width:560px}
input[type=file]{color:#f1eef7;margin-top:8px}button{background:#bba8ea;color:#241f2e;border:0;border-radius:10px;padding:10px 16px;font-weight:600;cursor:pointer}
#bar{height:8px;background:#3a3350;border-radius:4px;margin-top:10px;overflow:hidden}#fill{height:100%;width:0;background:#bba8ea;transition:width .2s}
small{color:#a9a1bc}</style></head><body>
<h1>OdinDrop - reception</h1>
<div class="card"><b>Depuis un PC :</b><br><code>curl -f --data-binary @jeu.tar http://$ip:$port/upload/jeu.tar</code><br>
<small>ou <code>tar -cf - dossier | curl --data-binary @- http://$ip:$port/upload/dossier.tar</code></small></div>
<div class="card"><b>Depuis ce navigateur :</b><br><span id="dest">${jsonEscape(dest.absolutePath)}</span><br>
<input id="f" type="file" multiple><br><button id="go">Envoyer</button><div id="bar"><div id="fill"></div></div><div id="msg"></div></div>
<div class="card"><b>Jeux presents :</b> <small id="stats"></small><ul id="list"></ul></div>
<script>
async function refresh(){const f=await (await fetch('/files')).json();const ul=document.getElementById('list');ul.innerHTML='';
document.getElementById('stats').textContent=(f.length+' entrees');for(const x of f){const li=document.createElement('li');
li.textContent=x.name+'  ('+x.count+' fichier(s), '+(x.size/1073741824).toFixed(2)+' Go)';ul.appendChild(li);}}
document.getElementById('go').onclick=async()=>{const files=document.getElementById('f').files;const fill=document.getElementById('fill');const msg=document.getElementById('msg');
for(const f of files){msg.textContent='Envoi de '+f.name+'...';fill.style.width='0';
const xhr=new XMLHttpRequest();xhr.open('POST','/upload/'+encodeURIComponent(f.name));
xhr.upload.onprogress=e=>{if(e.lengthComputable)fill.style.width=Math.round(e.loaded/e.total*100)+'%'};
await new Promise(r=>{xhr.onload=r;xhr.onerror=r;xhr.send(f);});msg.textContent='Recu : '+f.name;}
refresh();};refresh();
</script></body></html>"""
    }

    private fun dirSize(d: File): Long = try { d.walkTopDown().filter { it.isFile }.sumOf { it.length() } } catch (_: Exception) { 0 }
    private fun countFiles(d: File): Int = try { d.walkTopDown().count { it.isFile } } catch (_: Exception) { 0 }

    companion object {
        fun jsonEscape(s: String) = s.replace("\\", "\\\\").replace("\"", "\\\"")

        fun ipAddress(): String {
            try {
                val nis = NetworkInterface.getNetworkInterfaces()
                for (ni in nis) {
                    if (!ni.isUp || ni.isLoopback) continue
                    for (a in ni.inetAddresses) {
                        if (a is Inet4Address && !a.isLoopbackAddress) return a.hostAddress ?: ""
                    }
                }
            } catch (_: Exception) {}
            return "127.0.0.1"
        }
    }
}

/**
 * Extracteur tar en flux (suffisant pour les archives creees par tar/GNU tar :
 * ustar + GNU longname 'L' + pax 'x' + dossiers + fichiers reguliers).
 * Ecrit chaque fichier directement dans le dossier de destination.
 */
class TarExtractor(private val input: InputStream, private val dest: File) {
    private var pendingLongName: String? = null

    fun extract(): Long {
        var written = 0L
        val header = ByteArray(512)
        while (true) {
            if (!readFully(header)) break
            if (header.all { it.toInt() == 0 }) break
            val name = readString(header, 0, 100)
            val size = readOctal(header, 124, 12)
            val type = header[156].toInt().toChar()
            val prefix = readString(header, 345, 155).trimEnd('\u0000')
            val full = if (prefix.isNotEmpty()) "$prefix/$name" else name
            val entry = pendingLongName ?: full
            when (type) {
                'L' -> { // GNU longname : contenu = nom reel
                    val data = readExactly(size.toInt())
                    pendingLongName = String(data, Charsets.UTF_8).trimEnd('\u0000')
                    skipPad(size)
                    continue
                }
                'x', 'g' -> { // pax : on lit et ignore (path= possible)
                    val data = String(readExactly(size.toInt()), Charsets.UTF_8)
                    val m = Regex("\\d+ path=([^\\n]+)").find(data)
                    if (m != null) pendingLongName = m.groupValues[1]
                    skipPad(size)
                    continue
                }
                '5' -> {
                    val d = File(dest, sanitize(entry))
                    d.mkdirs()
                }
                '0', '\u0000' -> {
                    val target = File(dest, sanitize(entry))
                    target.parentFile?.mkdirs()
                    val out = BufferedOutputStream(target.outputStream(), 65536)
                    val remaining = size
                    var copied = 0L
                    val buf = ByteArray(65536)
                    while (copied < remaining) {
                        val want = minOf(buf.size.toLong(), remaining - copied).toInt()
                        val r = input.read(buf, 0, want)
                        if (r < 0) break
                        out.write(buf, 0, r)
                        copied += r
                    }
                    out.close()
                    written += copied
                    skipPad(size)
                }
                else -> skipPad(size) // ignoré (liens, etc.)
            }
            pendingLongName = null
        }
        return written
    }

    private fun sanitize(path: String): String {
        // pas de traversal hors du dossier de destination
        val parts = path.replace('\\', '/').split('/').filter { it.isNotEmpty() && it != "." }
        if (parts.any { it == ".." }) return "_refuse_" + parts.joinToString("_")
        return parts.joinToString(File.separator)
    }

    private fun skipPad(size: Long) {
        val pad = ((512 - (size % 512)) % 512).toInt()
        if (pad > 0) readExactly(pad)
    }

    private fun readExactly(n: Int): ByteArray {
        val b = ByteArray(n)
        readFully(b)
        return b
    }

    private fun readFully(b: ByteArray): Boolean {
        var off = 0
        while (off < b.size) {
            val r = input.read(b, off, b.size - off)
            if (r < 0) {
                // fin de flux : on complete par des zeros pour que l'extracteur s'arrete proprement
                if (off == 0) return false
                break
            }
            off += r
        }
        return true
    }

    private fun readString(b: ByteArray, off: Int, len: Int): String {
        var end = off
        while (end < off + len && b[end].toInt() != 0) end++
        return String(b, off, end - off, Charsets.UTF_8)
    }

    private fun readOctal(b: ByteArray, off: Int, len: Int): Long {
        // format octal, eventuellement binaire (base-256) pour les gros fichiers
        if (b[off].toInt() and 0x80 != 0) {
            var v = 0L
            for (i in 1 until len) v = (v shl 8) or (b[off + i].toLong() and 0xFF)
            return v
        }
        val s = readString(b, off, len).trim { it == ' ' || it == '\u0000' }
        if (s.isEmpty()) return 0
        return try { s.toLong(8) } catch (_: Exception) { 0 }
    }
}
