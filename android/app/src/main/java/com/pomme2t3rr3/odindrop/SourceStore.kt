package com.pomme2t3rr3.odindrop

import android.content.Context
import org.json.JSONArray

/**
 * Sources connues de l'app : "Mes jeux" (stockage local de la console) + les serveurs
 * OdinDrop du reseau (PC, autre console...). Persistees dans SharedPreferences.
 */
class SourceStore(context: Context) {
    private val prefs = context.getSharedPreferences("odindrop", Context.MODE_PRIVATE)

    data class Source(val label: String, val host: String, val port: Int)

    /** @return sources distantes (sans "Mes jeux") */
    fun load(): List<Source> {
        val raw = prefs.getString("sources", "[]") ?: "[]"
        val out = ArrayList<Source>()
        try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                out.add(Source(o.getString("label"), o.getString("host"), o.getInt("port")))
            }
        } catch (_: Exception) { }
        return out
    }

    fun save(sources: List<Source>) {
        val arr = JSONArray()
        for (s in sources) {
            arr.put(org.json.JSONObject().put("label", s.label).put("host", s.host).put("port", s.port))
        }
        prefs.edit().putString("sources", arr.toString()).apply()
    }

    /** Ajoute ou met a jour une source (meme hote+port = remplacement). @return true si nouvelle */
    fun add(list: MutableList<Source>, host: String, port: Int, label: String = ""): Boolean {
        val existing = list.indexOfFirst { it.host == host && it.port == port }
        if (existing >= 0) {
            list[existing] = list[existing].copy(label = if (label.isNotEmpty()) label else list[existing].label)
            save(list)
            return false
        }
        list.add(Source(label.ifEmpty { host }, host, port))
        save(list)
        return true
    }

    fun remove(list: MutableList<Source>, index: Int) {
        if (index in list.indices) {
            list.removeAt(index)
            save(list)
        }
    }
}
