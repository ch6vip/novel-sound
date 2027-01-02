package com.fqapp.fqapp

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationScriptsTest {
    private val rule = JSONObject().put("id", "demo").put("url", "https://speech.example/")
        .put("script", "function synthesize(){return '/speech'}")
    private val manifest = JSONObject().put("httpRuleId", "demo")
        .put("httpSources", JSONObject().put("demo", rule))
    private fun grant() = JSONObject(rule.toString()).put("_localScriptConsent", true)
    private fun check(source: JSONObject, selected: String? = "demo") = NativeNarrationScriptGrant.check(
        manifest, "demo", JSONArray().put(source).toString(), selected)

    @Test fun unchangedApprovedRuleIsUsableButNeverCopiesConsentIntoThePlan() {
        assertEquals(rule.toString(), check(grant()).toString())
        assertFalse(rule.has("_localScriptConsent"))
    }

    @Test fun revokedOrReplacedSourcesCannotRunEvenWhenIdsMatch() {
        assertThrows(IllegalArgumentException::class.java) { check(rule) }
        assertThrows(IllegalArgumentException::class.java) { check(grant(), null) }
        assertThrows(IllegalArgumentException::class.java) { check(grant().put("script", "changed")) }
        assertThrows(IllegalArgumentException::class.java) { check(grant().put("url", "https://other.example/")) }
        assertThrows(IllegalArgumentException::class.java) { check(grant().put("allowLocalTarget", true)) }
        assertThrows(IllegalArgumentException::class.java) { check(grant().put("header", JSONObject().put("Authorization", "changed"))) }
        assertThrows(IllegalArgumentException::class.java) { check(grant().put("option_values", JSONObject().put("token", "changed"))) }
    }

    @Test fun eachIntermediateHttpSendRequiresTheCurrentLiveJobAndGrant() {
        fun allows(source: JSONObject = grant(), selected: String? = "demo",
                   current: Boolean = true, closed: Boolean = false, cancelled: Boolean = false) =
            NativeNarrationScriptGrant.permitsHttp(manifest, "demo", JSONArray().put(source).toString(), selected,
                current, closed, cancelled)
        assertTrue(allows())
        assertFalse(allows(current = false))
        assertFalse(allows(closed = true))
        assertFalse(allows(cancelled = true))
        assertFalse(allows(source = rule))
        assertFalse(allows(selected = "another"))
        assertFalse(allows(source = grant().put("url", "https://other.example/")))
        assertFalse(allows(source = grant().put("header", JSONObject().put("Cookie", "changed"))))
        assertFalse(NativeNarrationScriptGrant.permitsHttp(manifest, "other", JSONArray().put(grant()).toString(),
            "demo", current = true, closed = false, cancelled = false))
    }
}
