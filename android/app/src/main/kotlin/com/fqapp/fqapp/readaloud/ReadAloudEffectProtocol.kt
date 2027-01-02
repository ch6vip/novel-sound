package com.fqapp.fqapp.readaloud

import android.os.Bundle

internal object ReadAloudEffectProtocol {
    const val CREATE = 1
    const val UPDATE = 2
    const val RESIZE = 3
    const val DESTROY = 4
    const val READY = 10
    const val ERROR = 11
    const val ALIVE = 12
    const val TIMEOUT_MS = 10_000L

    fun values(value: Map<String, String>) = Bundle().apply {
        for ((key, text) in value) putString(key, text)
    }

    fun values(bundle: Bundle): Map<String, String> {
        require(bundle.size() <= 32)
        return ReadAloudEffectSecurity.values(bundle.keySet().associateWith { bundle.getString(it) })
    }
}
