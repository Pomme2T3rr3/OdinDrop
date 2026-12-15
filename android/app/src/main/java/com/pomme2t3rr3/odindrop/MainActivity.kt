package com.pomme2t3rr3.odindrop

import android.app.Activity
import android.content.Intent
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.provider.Settings
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

/**
 * OdinDrop sur console. Entierement pilote a la manette (aucun ListView : le focus
 * est gere a la main dans une colonne de cartes, ce qui marche avec les touches
 * DPAD, le stick et les evenements KEYCODE_BUTTON_* des manettes Android).
 *
 *   D-pad / stick : se deplacer dans la liste
 *   A             : confirmer
 *   B             : precedent (Reception) / quitter
 *   L1 / R1       : changer de source (Mes jeux / 192.168.0.188)
 *   Start         : demarrer / arreter le serveur HTTP (8787)
 *   Select        : rafraichir
 */
class MainActivity : Activity() {

    companion object {
        const val APP_BG = 0xFF1D1927.toInt()
        const val SIDEBAR_BG = 0xFF221E2E.toInt()
        const val PANEL_BG = 0xFF27222F.toInt()
        const val CARD_BG = 0xFF2E2939.toInt()
        const val CARD_HOVER = 0xFF3A3447.toInt()
        const val ACCENT = 0xFFBBA8EA.toInt()
        const val ACCENT_DARK = 0xFF241F2E.toInt()
        const val TEXT_PRIMARY = 0xFFF1EEF7.toInt()
        const val TEXT_SECONDARY = 0xFFA9A1BC.toInt()
        const val TEXT_MUTED = 0xFF7C7590.toInt()
        const val GREEN = 0xFF7BD88F.toInt()
        const val RED = 0xFFE86A6A.toInt()
        const val BORDER = 0xFF3A3350.toInt()

        const val KIND_LOG = 0
        const val KIND_GAME = 1
        const val KIND_REMOTE = 2
        const val KIND_BACK = 3
        const val KIND_INFO = 4
        const val KIND_ADD_SOURCE = 5
    }

    private lateinit var server: TransferServer
    private lateinit var destDir: File
    private val io = Executors.newSingleThreadExecutor()

    // sidebar
    private lateinit var statusDot: View
    private lateinit var statusText: TextView
    private lateinit var urlText: TextView
    private lateinit var storageText: TextView
    private lateinit var sourcesCol: LinearLayout
    private val sources = ArrayList<Source>()
    private var sourceIndex = 0
    private lateinit var store: SourceStore

    // header
    private lateinit var headerTitle: TextView
    private lateinit var headerSub: TextView
    private lateinit var headerChip: TextView

    // contenu
    private lateinit var scrollView: ScrollView
    private lateinit var listCol: LinearLayout
    private val rows = ArrayList<Row>()
    private var focusPos = 0

    private data class Source(val label: String, val kind: Int, val host: String = "", val port: Int = 8787)
    private data class Row(
        val id: String,
        val name: String,
        val meta: String,
        val badge: String = "",
        val kind: Int = KIND_REMOTE,
        val size: Long = 0
    )

    private var currentHost = "192.168.0.188"
    private var currentPort = 8787

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        destDir = File(getSharedPreferences("odindrop", MODE_PRIVATE).getString("dest", File(Environment.getExternalStorageDirectory(), "Roms").absolutePath)!!)
        requestStorageAccess()

        server = TransferServer(
            context = this,
            port = 8787,
            destProvider = { destDir },
            onLog = { line -> runOnUiThread { addLogRow(line) } },
            onFilesChanged = { runOnUiThread { if (sourceIndex == 0) loadSource() } }
        )
        sources.add(Source("Mes jeux", 0))
        store = SourceStore(this)
        for (s in store.load()) sources.add(Source(s.label, 1, s.host, s.port))
        // source locale de la console (elle-meme) : garde la compatibilite
        if (sources.none { it.kind == 1 && it.host == "192.168.0.188" }) {
            sources.add(Source("192.168.0.188 (console)", 1, "192.168.0.188", 8787))
        }

        setContentView(buildUi())
        listCol.setOnHierarchyChangeListener(object : ViewGroup.OnHierarchyChangeListener { override fun onChildViewAdded(parent: View?, child: View?) {} override fun onChildViewRemoved(parent: View?, child: View?) {} })
        server.start()
        renderSidebar()
        selectSource(0)
        discoverSources()
    }

    /** Cherche un serveur OdinDrop sur le reseau (PC qui a lance odin-pc-server.py, autre console). */
    private fun discoverSources() {
        io.execute {
            val ip = TransferServer.ipAddress()
            val prefix = ip.substring(0, ip.lastIndexOf('.') + 1)
            val found = ArrayList<Pair<String, Int>>()
            // hotes prioritaires : le PC habituel (Ethernet 2 -> 192.168.0.196) et la passerelle
            val hosts = ArrayList<String>()
            hosts.add(prefix + "196"); hosts.add(prefix + "1"); hosts.add(prefix + "100")
            for (i in 1..254) if (i != 196 && i != 1 && i != 100) hosts.add(prefix + i)
            val pool = java.util.concurrent.Executors.newFixedThreadPool(8)
            val latch = java.util.concurrent.CountDownLatch(hosts.size)
            for (h in hosts) {
                pool.execute {
                    try {
                        var ok = false
                        for (port in intArrayOf(8787, 8788, 8789, 8790, 8791, 8792)) {
                            val c = ServerClient(h, port)
                            c.timeoutMs = 120
                            val info = c.ping()
                            if (info != null && info.running) { synchronized(found) { found.add(h to port) }; ok = true; break }
                        }
                        if (!ok) { /* rien sur ce port */ }
                    } catch (_: Exception) { } finally { latch.countDown() }
                }
            }
            latch.await(20, java.util.concurrent.TimeUnit.SECONDS)
            pool.shutdownNow()
            runOnUiThread {
                var added = 0
                for ((h, p) in found) {
                    if (sources.none { it.host == h && it.port == p }) {
                        val label = (if (h == "192.168.0.188") "Console $h" else "PC $h") + (if (p == 8787) "" else ":$p")
                        sources.add(Source(label, 1, h, p))
                        val remote = ArrayList<SourceStore.Source>()
                        for (s in sources) if (s.kind == 1) remote.add(SourceStore.Source(s.label, s.host, s.port))
                        store.save(remote)
                        added++
                    }
                }
                if (added > 0) {
                    renderSources()
                    toast("$added source(s) trouvee(s)")
                }
            }
        }
    }

    // ------------------------------------------------------------------ helpers UI

    private fun dp(v: Int): Int = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    private fun rounded(color: Int, radius: Int, strokeDp: Int = 0, strokeColor: Int = 0): GradientDrawable {
        val d = GradientDrawable()
        d.shape = GradientDrawable.RECTANGLE
        d.cornerRadius = dp(radius).toFloat()
        d.setColor(color)
        if (strokeDp > 0) d.setStroke(dp(strokeDp), strokeColor)
        return d
    }

    private fun lpTop(w: Int, h: Int, topDp: Int): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(w, h).apply { topMargin = dp(topDp) }

    private fun tv(text: CharSequence, size: Float, color: Int, bold: Boolean = false): TextView =
        TextView(this).apply {
            this.text = text
            setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
            setTextColor(color)
            if (bold) setTypeface(typeface, Typeface.BOLD)
            includeFontPadding = false
        }

    private fun human(b: Long): String {
        var v = b.toDouble(); val u = arrayOf("o", "Ko", "Mo", "Go"); var i = 0
        while (v >= 1024 && i < 3) { v /= 1024; i++ }
        return if (i == 0) "${b} ${u[0]}" else String.format(Locale.ROOT, "%.1f %s", v, u[i])
    }

    private fun toast(msg: String) = Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()

    private fun sectionLabel(text: String): TextView = tv(text, 9f, TEXT_MUTED, true).apply { letterSpacing = 0.14f }

    // ------------------------------------------------------------------ UI

    private fun buildUi(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(APP_BG)
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        }

        // barre de titre
        val titleBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(24), dp(12), dp(20), dp(8))
        }
        titleBar.addView(tv("\uE7F8", 16f, ACCENT_DARK, true).apply {
            gravity = Gravity.CENTER
            background = rounded(ACCENT, 9)
            layoutParams = LinearLayout.LayoutParams(dp(30), dp(30))
        }.apply { setTypeface(Typeface.create("sans-serif", Typeface.BOLD)) })
        headerTitle = tv("", 18f, TEXT_PRIMARY, true).apply { setPadding(dp(11), 0, dp(8), 0) }
        titleBar.addView(headerTitle)
        headerSub = tv("", 12f, TEXT_MUTED).apply { layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f) }
        titleBar.addView(headerSub)
        headerChip = tv("", 10.5f, ACCENT).apply {
            background = rounded(0xFF38324A.toInt(), 8)
            setPadding(dp(10), dp(4), dp(10), dp(4))
            visibility = View.GONE
        }
        titleBar.addView(headerChip)
        root.addView(titleBar)

        val body = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        }

        // ---- sidebar
        val side = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = rounded(SIDEBAR_BG, 0)
            setPadding(dp(16), dp(12), dp(16), dp(12))
            layoutParams = LinearLayout.LayoutParams(dp(280), ViewGroup.LayoutParams.MATCH_PARENT)
        }
        side.addView(sectionLabel("SERVEUR"))
        val statusCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = rounded(PANEL_BG, 13)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            layoutParams = lpTop(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 6)
        }
        val statusRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        statusDot = View(this).apply {
            background = rounded(GREEN, 5)
            layoutParams = LinearLayout.LayoutParams(dp(8), dp(8)).apply { rightMargin = dp(8) }
        }
        statusRow.addView(statusDot)
        statusText = tv("", 13.5f, TEXT_PRIMARY, true)
        statusRow.addView(statusText)
        statusCard.addView(statusRow)
        urlText = tv("", 11.5f, ACCENT).apply { setPadding(0, dp(6), 0, 0); setLineSpacing(dp(1).toFloat(), 1f) }
        statusCard.addView(urlText)
        side.addView(statusCard)

        side.addView(sectionLabel("STOCKAGE").apply { layoutParams = lpTop(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, 16) })
        storageText = tv("", 11.5f, TEXT_SECONDARY).apply { setLineSpacing(dp(2).toFloat(), 1f) }
        side.addView(storageText)

        side.addView(sectionLabel("SOURCES").apply { layoutParams = lpTop(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, 16) })
        sourcesCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        side.addView(sourcesCol)
        side.addView(tv("+ Ajouter un PC", 11.5f, ACCENT, true).apply {
            setPadding(dp(11), dp(7), dp(11), dp(7))
            layoutParams = lpTop(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 2)
        }.apply {
            // bouton tactile : ouvre la saisie d'adresse
            setOnClickListener { openAddSourceDialog() }
        })

        side.addView(View(this).apply { layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f) })
        side.addView(sectionLabel("MANETTE"))
        side.addView(tv("A  Confirmer\nB  Précédent / Quitter\nL1 / R1  Sources   START  Serveur", 10.5f, TEXT_SECONDARY).apply { setLineSpacing(dp(4).toFloat(), 1f) })
        body.addView(side)

        // ---- contenu : panneau scrollable de cartes focusables
        val right = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(22), dp(6), dp(22), dp(10))
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f)
        }
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(2), dp(2), dp(2), dp(2))
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        }
        scrollView = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            isFillViewport = true
            clipToPadding = true
            setPadding(0, dp(2), 0, dp(2))
            setBackgroundColor(0x00000000)
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        }
        listCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        }
        scrollView.addView(listCol)
        panel.addView(scrollView)
        right.addView(panel)
        body.addView(right)
        root.addView(body)
        return root
    }

    private fun renderSources() {
        sourcesCol.removeAllViews()
        for ((i, s) in sources.withIndex()) {
            val item = tv(s.label, 12.5f, if (i == sourceIndex) ACCENT_DARK else TEXT_PRIMARY, true).apply {
                background = rounded(if (i == sourceIndex) ACCENT else CARD_BG, 10)
                setPadding(dp(11), dp(8), dp(11), dp(8))
                layoutParams = lpTop(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 5)
            }
            sourcesCol.addView(item)
        }
    }

    private fun renderSidebar() {
        val running = server.isRunning
        statusText.text = if (running) "Serveur actif" else "Serveur arrêté"
        statusDot.background = rounded(if (running) GREEN else RED, 5)
        urlText.text = if (running) "http://${TransferServer.ipAddress()}:8787\n/upload/jeu.tar" else "START pour démarrer"
        val free = try { StatFs(destDir.absolutePath).availableBytes } catch (_: Exception) { 0L }
        storageText.text = "${destDir.absolutePath}\n${human(free)} libre"
        renderSources()
    }

    // ------------------------------------------------------------------ liste (focus gere a la main)

    private fun rebuildList() {
        listCol.removeAllViews()
        // on garde une marge de securite : pas plus de 300 lignes affichees a la fois (perf)
        val count = minOf(rows.size, 300)
        if (focusPos >= count) focusPos = maxOf(0, count - 1)
        for (i in 0 until count) {
            listCol.addView(buildRowView(i, rows[i]))
        }
    }

    private fun buildRowView(index: Int, r: Row): LinearLayout {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = rounded(CARD_BG, 13, 1, BORDER)
            setPadding(dp(14), dp(8), dp(14), dp(8))
            layoutParams = lpTop(ViewGroup.LayoutParams.MATCH_PARENT, dp(60), 8)
        }
        val icon = tv("\uE8B7", 15f, ACCENT).apply {
            gravity = Gravity.CENTER
            background = rounded(0xFF39334A.toInt(), 10)
            layoutParams = LinearLayout.LayoutParams(dp(32), dp(32)).apply { rightMargin = dp(11) }
            setTypeface(Typeface.create("sans-serif", Typeface.BOLD))
        }
        row.addView(icon)
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        col.addView(tv(r.name, 14f, TEXT_PRIMARY, true).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.END })
        col.addView(tv(r.meta, 11.5f, TEXT_MUTED).apply { setPadding(0, dp(3), 0, 0); maxLines = 1; ellipsize = TextUtils.TruncateAt.END })
        row.addView(col)
        if (r.badge.isNotEmpty()) {
            row.addView(tv(r.badge, 10f, when (r.kind) {
                KIND_LOG -> if (r.badge.contains("!")) RED else GREEN
                KIND_GAME, KIND_REMOTE -> ACCENT
                else -> TEXT_SECONDARY
            }).apply {
                background = rounded(0xFF38324A.toInt(), 8)
                setPadding(dp(9), dp(3), dp(9), dp(3))
            })
        }
        applyRowFocus(row, index == focusPos, false)
        return row
    }

    private fun applyRowFocus(row: LinearLayout, focused: Boolean, animate: Boolean = true) {
        (row.background as? GradientDrawable)?.let {
            it.setColor(if (focused) CARD_HOVER else CARD_BG)
            it.setStroke(dp(2), if (focused) ACCENT else BORDER)
        }
        row.animate().cancel()
        row.scaleX = 1f; row.scaleY = 1f
    }

    private fun moveFocus(delta: Int) {
        if (rows.isEmpty()) return
        val max = minOf(rows.size, 300) - 1
        val next = (focusPos + delta).coerceIn(0, max)
        if (next == focusPos) return
        val old = listCol.getChildAt(focusPos)
        focusPos = next
        val cur = listCol.getChildAt(focusPos)
        if (old != null) applyRowFocus(old as LinearLayout, false)
        if (cur != null) {
            applyRowFocus(cur as LinearLayout, true)
            scrollView.post { scrollView.smoothScrollTo(0, cur.top - dp(8)) }
        }
    }

    // ------------------------------------------------------------------ sources

    private fun selectSource(index: Int) {
        sourceIndex = ((index % sources.size) + sources.size) % sources.size
        focusPos = 0
        renderSources()
        loadSource()
    }

    private fun loadSource() {
        val s = sources[sourceIndex]
        rows.clear()
        focusPos = 0
        headerChip.visibility = View.GONE
        if (s.kind == 0) {
            headerTitle.text = "Mes jeux"
            headerSub.text = "  -  ${destDir.absolutePath}"
            val entries = try { destDir.listFiles()?.sortedBy { it.name.lowercase(Locale.ROOT) } } catch (_: Exception) { null }
            if (entries != null) {
                for (f in entries) {
                    val count = if (f.isDirectory) try { f.walkTopDown().count { it.isFile } } catch (_: Exception) { 0 } else 1
                    val size = if (f.isDirectory) try { f.walkTopDown().filter { it.isFile }.sumOf { it.length() } } catch (_: Exception) { 0L } else f.length()
                    val k = if (f.isDirectory) "romfs" else f.extension.lowercase().ifEmpty { "rom" }; rows.add(Row(f.name, f.name, "$count fichier(s)  -  ${human(size)}  -  ${f.absolutePath}", k, KIND_GAME, size))
                }
            }
            if (rows.isEmpty()) rows.add(Row("__empty__", "Aucun jeu", "Le dossier ${destDir.absolutePath} est vide", "", KIND_INFO))
            rows.add(Row("__add_source__", "Ajouter une source (PC)", "Appui A : saisir l'adresse d'un PC qui lance odin-pc-server.py", "USB/ADB", KIND_ADD_SOURCE))
            rows.add(Row("__add_source2__", "Chercher sur le reseau", "Appui A : balayer le sous-reseau (port 8787)", "A", KIND_ADD_SOURCE))
            rebuildList()
        } else {
            headerTitle.text = "Récupérer"
            headerSub.text = "  -  ${s.label}:${s.port}"
            if (s.host == "192.168.0.188") headerSub.text = "  -  ${s.label}  (capture/ecriture locale)"
            currentHost = s.host
            currentPort = s.port
            headerChip.visibility = View.VISIBLE
            headerChip.text = "connexion..."
            io.execute {
                val c = ServerClient(s.host, s.port)
                val info = c.ping()
                c.timeoutMs = 45000
                val files = if (info == null) emptyList() else try { c.files() } catch (_: Exception) { emptyList() }
                runOnUiThread {
                    headerChip.visibility = View.GONE
                    rows.clear()
                    if (info == null) {
                        headerSub.text = "  -  serveur injoignable (${s.host}:${s.port})"
                        rows.add(Row("__info__", "Serveur injoignable", "Vérifie que l'app est ouverte sur l'hôte et sur le même réseau", "hors ligne", KIND_INFO))
                    } else {
                        headerSub.text = if (info.files > 0) "  -  ${info.ip}:${info.port}  -  ${info.files} entrée(s)  -  ${human(info.free)} libre" else "  -  ${info.ip}:${info.port}  -  ${human(info.free)} libre"
                        for (f in files) {
                            val k = f.kind.ifEmpty { if (f.dir) "romfs" else f.name.substringAfterLast('.', "").lowercase().ifEmpty { "rom" } }; rows.add(Row(f.name, f.name, "${f.count} fichier(s)  -  ${human(f.size)}", k, KIND_REMOTE, f.size))
                        }
                        if (rows.isEmpty()) rows.add(Row("__empty__", "Dossier vide", "Aucun jeu sur ${info.ip}:${info.port}", "", KIND_INFO))
                        rows.add(Row("__info__", "Serveur distant ${info.ip}:${info.port}", "En ligne  -  ${info.files} entrée(s)  -  ${human(info.free)} libre", if (info.running) "en ligne" else "arrêté", KIND_INFO))
                    }
                    rebuildList()
                }
            }
        }
    }

    private fun activateFocus() {
        val r = rows.getOrNull(focusPos) ?: return
        when (r.kind) {
            KIND_GAME -> toast("${r.name}  -  ${human(r.size)}  (.${r.badge})")
            KIND_REMOTE -> toast("${r.name}  -  ${human(r.size)}  (.${r.badge})")
            KIND_ADD_SOURCE -> {
                if (r.id == "__add_source__") openAddSourceDialog() else discoverSources()
            }
            KIND_LOG, KIND_INFO -> {}
            else -> {}
        }
    }

    /** Saisie manuelle d'une source (PC) : affiche un EditText et ajoute la source. */
    private fun openAddSourceDialog() {
        val edit = android.widget.EditText(this).apply {
            hint = "192.168.0.196"
            setText("192.168.0.196")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            setTextColor(TEXT_PRIMARY)
            setHintTextColor(TEXT_MUTED)
            setBackgroundColor(0xFF2A2537.toInt())
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }
        val title = tv("Adresse du PC (IP ou IP:port)", 16f, TEXT_PRIMARY, true)
        val wrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(20), dp(24), dp(10))
            setBackgroundColor(APP_BG)
            addView(title)
            addView(edit, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(12) })
        }
        try {
            android.app.AlertDialog.Builder(this)
                .setView(wrap)
                .setPositiveButton("Ajouter") { _, _ ->
                    val raw = edit.text.toString().trim()
                    if (raw.isNotEmpty()) {
                        val host = if (raw.contains(":")) raw.substringBefore(":") else raw
                        val port = if (raw.contains(":")) (raw.substringAfter(":").toIntOrNull() ?: 8787) else 8787
                        sources.add(Source("PC $host", 1, host, port))
                        val remote = ArrayList<SourceStore.Source>()
                        for (s in sources) if (s.kind == 1) remote.add(SourceStore.Source(s.label, s.host, s.port))
                        store.save(remote)
                        renderSources()
                        selectSource(sources.size - 1)
                        toast("Source ajoutee : $host:$port")
                    }
                }
                .setNegativeButton("Annuler", null)
                .show()
        } catch (e: Exception) {
            toast("Erreur: ${e.message}")
        }
    }

    private fun addLogRow(line: String) {
        if (sourceIndex != 0) return
        if (line.startsWith("Recu") || line.startsWith("Serveur")) {
            // journal integre a l'onglet Mes jeux ? non : juste toast en haut
        }
        toast(line)
    }

    // ------------------------------------------------------------------ manette

    private fun onStartPressed() {
        android.util.Log.println(3, "ODKEY", "IN-START before=" + server.isRunning)
        try {
            if (server.isRunning) server.stop() else server.start()
            renderSidebar()
            android.util.Log.println(3, "ODKEY", "AFTER-START running=" + server.isRunning)
            toast(if (server.isRunning) "Serveur demarre (port 8787)" else "Serveur arrete")
        } catch (e: Exception) {
            if (BuildConfig.DEBUG) android.util.Log.println(6, "ODERR", "START: " + e)
        }
    }

        override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        android.util.Log.println(3, "ODKEY", "onKeyDown=" + keyCode)
        // Valeurs brutes (constantes KeyEvent non fiables pour les boutons manette sur cette ROM).
        // 19/20 = D-pad, 23/66 = A, 96 = START, 102 = R1, 104 = L1, 4 = B, 109 = SELECT.
        if (keyCode == 19) { moveFocus(-1); return true }
        if (keyCode == 20) { moveFocus(1); return true }
        if (keyCode == 23 || keyCode == 66) { activateFocus(); return true }
        if (keyCode == 102 || keyCode == 103) { selectSource(sourceIndex + 1); return true }
        if (keyCode == 104 || keyCode == 105) { selectSource(sourceIndex - 1); return true }
        if (keyCode == 96 || keyCode == 108) { onStartPressed(); return true }
        if (keyCode == 109) { loadSource(); toast("Rafraichi"); return true }
        if (keyCode == 3 || keyCode == 84) { openAddSourceDialog(); return true }
        if (keyCode == 4) {
            if (sourceIndex != 0) { selectSource(0); return true }
            return super.onKeyDown(keyCode, event)
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onResume() {
        super.onResume()
        renderSidebar()
    }

    override fun onDestroy() {
        server.stop()
        io.shutdownNow()
        super.onDestroy()
    }

    private fun requestStorageAccess() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && !Environment.isExternalStorageManager()) {
                val i = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                i.data = Uri.parse("package:$packageName")
                startActivity(i)
            }
        } catch (_: Exception) {
            try { startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)) } catch (_: Exception) {}
        }
    }
}
