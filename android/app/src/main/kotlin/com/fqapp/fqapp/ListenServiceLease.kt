package com.fqapp.fqapp

/** Main-thread lifecycle identity, independent of cancellable startup receipts. */
internal class ListenServiceLease {
    data class Token(val serial: Long, val owner: String, val revision: Long)
    private var serial = 0L
    private var retired: Token? = null
    var current: Token? = null
        private set

    fun request(owner: String, revision: Long): Token {
        // Metadata/progress refreshes are not replacement playback sessions.
        current?.takeIf { it.owner == owner && it.revision == revision }?.let { return it }
        // A queued progress update cannot resurrect an exited service or suppress its callback.
        retired?.takeIf { it.owner == owner && it.revision == revision }?.let { return it }
        retired = null
        return Token(++serial, owner, revision).also { current = it }
    }

    fun match(owner: String, serial: Long): Token? =
        current?.takeIf { it.owner == owner && it.serial == serial }

    fun retire(token: Token): Boolean {
        if (current != token) return false
        current = null
        retired = token
        return true
    }

    fun isRetired(token: Token): Boolean = current == null && serial == token.serial

    fun clear(owner: String? = null): Boolean {
        if (owner != null && current != null && current?.owner != owner) return false
        current = null
        retired = null
        ++serial
        return true
    }
}
