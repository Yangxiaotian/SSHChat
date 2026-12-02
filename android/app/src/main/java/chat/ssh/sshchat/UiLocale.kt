package chat.ssh.sshchat

import android.content.Context

/** In-app UI language (independent of system locale). */
enum class UiLocale(val code: String) {
    ZH("zh"),
    EN("en");

    fun toggle(): UiLocale = if (this == ZH) EN else ZH

    companion object {
        private const val PREFS = "sshchat_ui"
        private const val KEY = "ui_locale"

        fun load(context: Context): UiLocale {
            val raw = prefs(context).getString(KEY, null)
            return fromCode(raw) ?: defaultForDevice()
        }

        fun save(context: Context, locale: UiLocale) {
            prefs(context).edit().putString(KEY, locale.code).apply()
        }

        fun fromCode(raw: String?): UiLocale? = when (raw?.trim()?.lowercase()) {
            "zh", "zh-cn", "zh_cn", "chinese", "中文" -> ZH
            "en", "en-us", "en_us", "english", "英文" -> EN
            else -> null
        }

        private fun defaultForDevice(): UiLocale {
            val lang = java.util.Locale.getDefault().language.lowercase()
            return if (lang.startsWith("zh")) ZH else EN
        }

        private fun prefs(context: Context) =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    }
}
