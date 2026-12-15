package com.pomme2t3rr3.odindrop

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.provider.Settings
import android.view.KeyEvent
import android.view.ViewGroup
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView
import java.io.File
import java.util.Locale

/**
 * Ecran unique, pilote a la manette :
 *   D-pad / stick : navigation Android TV (focus)
 *   A : confirmer      B : retour
 *   L1 / R1 : onglets Reception / Jeux
 *   Start : demarrer / arreter le serveur
 */
class MainActivity : Activity() {
    private lateinit var server: TransferServer
    private lateinit var statusLine: TextView
    private lateinit var urlLine: TextView
    private lateinit var list: ListView
    private lateinit var tabReceive: Button
    private lateinit var tabGames: Button
    private var tab = 0
    private val logLines = ArrayDeque<String>()
    private val games = ArrayList<String>()
    private var destDir: File = File(Environment.getExternalStorageDirectory(), "Roms")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val title = TextView(this).apply {
            text = "OdinDrop"
            textSize = 26f
            setTextColor(0xFFF1EEF7.toInt())
            setPadding(24, 16, 24, 4)
        }
        statusLine = TextView(this).apply {
            textSize = 16f
            setTextColor(0xFFBBA8EA.toInt())
            setPadding(24, 0, 24, 4)
        }
        urlLine = TextView(this).apply {
            textSize = 17f
            setTextColor(0xFFF1EEF7.toInt())
            setPadding(24, 0, 24, 8)
        }
        tabReceive = mkTab("Réception")
        tabGames = mkTab("Jeux")
        val tabs = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(24, 8, 24, 8)
        }
        tabs.addView(tabReceive)
        tabs.addView(tabGames)
        list = ListView(this).apply {
            setBackgroundColor(0xFF1D1927.toInt())
            divider = null
        }

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(0xFF1D1927.toInt())
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            addView(title)
            addView(statusLine)
            addView(urlLine)
            addView(tabs)
            addView(list, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        }
        setContentView(root)

        destDir = File(getSharedPreferences("odindrop", MODE_PRIVATE).getString("dest", destDir.absolutePath)!!)
        requestStorageAccess()

        server = TransferServer(
            context = this,
            port = 8787,
            destProvider = { destDir },
            onLog = { line -> runOnUiThread { addLog(line) } },
            onFilesChanged = { runOnUiThread { refreshGames() } }
        )
        tabReceive.setOnClickListener { selectTab(0) }
        tabGames.setOnClickListener { selectTab(1) }
        selectTab(0)
        server.start()
        refreshGames()
        // auto-test de l'extracteur tar (aucun emulateur necessaire) : trace dans le journal (brouillon uniquement)
        if (BuildConfig.DEBUG) {
            addLog(TarSelfTest.run(File(filesDir, "selftest")))
        }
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

    private fun mkTab(label: String): Button = Button(this).apply {
        text = label
        isFocusable = true
        setTextColor(0xFFF1EEF7.toInt())
        setPadding(28, 12, 28, 12)
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { marginEnd = 12 }
    }

    private fun addLog(line: String) {
        val stamp = android.text.format.DateFormat.format("HH:mm:ss", System.currentTimeMillis())
        logLines.addFirst("[$stamp] $line")
        while (logLines.size > 14) logLines.removeLast()
        if (tab == 0) renderReceive()
    }

    private fun renderReceive() {
        val adapter = ArrayAdapter(this, android.R.layout.simple_list_item_1, logLines.toList())
        list.adapter = adapter
        adapter.notifyDataSetChanged()
        val ip = TransferServer.ipAddress()
        statusLine.text = if (server.isRunning) "Serveur actif sur le port 8787" else "Serveur arrête (START pour démarrer)"
        statusLine.setTextColor(if (server.isRunning) 0xFF7BD88F.toInt() else 0xFFE86A6A.toInt())
        urlLine.text = "PC vers http://$ip:8787/upload/jeu.tar"
    }

    private fun refreshGames() {
        games.clear()
        val entries = try { destDir.listFiles()?.sortedBy { it.name.lowercase(Locale.ROOT) } } catch (_: Exception) { null }
        if (entries != null) {
            for (f in entries) {
                val count = if (f.isDirectory) try { f.walkTopDown().count { it.isFile } } catch (_: Exception) { 0 } else 1
                val size = if (f.isDirectory) try { f.walkTopDown().filter { it.isFile }.sumOf { it.length() } } catch (_: Exception) { 0L } else f.length()
                val kind = if (f.isDirectory) "dossier" else "fichier"
                games.add("${f.name}\n%s  -  %d fichiers  -  %s".format(kind, count, human(size)))
            }
        }
        if (tab == 1) {
            val adapter = ArrayAdapter(this, android.R.layout.simple_list_item_1, games)
            list.adapter = adapter
            val free = try { StatFs(destDir.absolutePath).availableBytes } catch (_: Exception) { 0L }
            urlLine.text = "Dest : ${destDir.absolutePath}  -  ${human(free)} libre"
        }
    }

    private fun human(b: Long): String {
        var v = b.toDouble(); val u = arrayOf("o", "Ko", "Mo", "Go"); var i = 0
        while (v >= 1024 && i < 3) { v /= 1024; i++ }
        return if (i == 0) "${b} ${u[0]}" else String.format(Locale.ROOT, "%.1f %s", v, u[i])
    }

    private fun selectTab(index: Int) {
        tab = if (index == 1) 1 else 0
        if (tab == 0) renderReceive() else refreshGames()
        tabReceive.alpha = if (tab == 0) 1f else 0.6f
        tabGames.alpha = if (tab == 1) 1f else 0.6f
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        return when (keyCode) {
            KeyEvent.KEYCODE_BUTTON_L1, KeyEvent.KEYCODE_DPAD_LEFT -> { selectTab(0); true }
            KeyEvent.KEYCODE_BUTTON_R1, KeyEvent.KEYCODE_DPAD_RIGHT -> { selectTab(1); true }
            KeyEvent.KEYCODE_BUTTON_START -> {
                if (server.isRunning) server.stop() else server.start()
                renderReceive()
                true
            }
            KeyEvent.KEYCODE_BACK -> { if (tab == 1) { selectTab(0); true } else super.onKeyDown(keyCode, event) }
            else -> super.onKeyDown(keyCode, event)
        }
    }

    override fun onResume() {
        super.onResume()
        if (server.isRunning) renderReceive()
    }

    override fun onDestroy() {
        server.stop()
        super.onDestroy()
    }
}
