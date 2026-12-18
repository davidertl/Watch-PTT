package com.example.watchptt.core

import com.example.watchptt.core.protocol.DisplayName
import com.example.watchptt.core.protocol.Role
import com.example.watchptt.core.util.InviteCode
import com.example.watchptt.core.util.ServerUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class InviteCodeAndUrlTest {

    @Test
    fun normalizesCrockfordInput() {
        assertEquals("ABCD1234WXYZ", InviteCode.normalize("ABCD-1234-WXYZ"))
        assertEquals("ABCD1234WXYZ", InviteCode.normalize(" abcd 1234 wxyz "))
        assertEquals("0011ABCDEFGH", InviteCode.normalize("oOiL-abcd-efgh"))
        assertEquals("ABCD-1234-WXYZ", InviteCode.normalizeForDisplay("abcd1234wxyz"))
    }

    @Test
    fun rejectsInvalidCodes() {
        assertNull(InviteCode.normalize("ABCD-1234-WXY")) // too short
        assertNull(InviteCode.normalize("ABCD-1234-WXYZ0")) // too long
        assertNull(InviteCode.normalize("ABCD-1234-WXYU")) // U is not in the alphabet
        assertNull(InviteCode.normalize("ABCD_1234_WXYZ"))
        assertNull(InviteCode.normalize(""))
    }

    @Test
    fun formatsPartialInput() {
        assertEquals("", InviteCode.formatPartial(""))
        assertEquals("AB", InviteCode.formatPartial("ab"))
        assertEquals("ABCD-1", InviteCode.formatPartial("abcd1"))
        assertEquals("ABCD-0111-WXYZ", InviteCode.formatPartial("abcd-oilI-wxyz-extra"))
        assertEquals("ABCD", InviteCode.formatPartial("a!b?c-d"))
    }

    @Test
    fun serverUrlNormalization() {
        assertEquals("https://ptt.example.com", ServerUrl.normalize("ptt.example.com"))
        assertEquals("https://ptt.example.com", ServerUrl.normalize(" https://ptt.example.com/ "))
        assertEquals("https://ptt.example.com", ServerUrl.normalize("https://ptt.example.com/some/path?x=1"))
        assertEquals("https://ptt.example.com:8443", ServerUrl.normalize("https://ptt.example.com:8443"))
        assertNull(ServerUrl.normalize("http://ptt.example.com"))
        assertNull(ServerUrl.normalize("http://localhost:3000"))
        assertEquals("http://localhost:3000", ServerUrl.normalize("http://localhost:3000", allowCleartextLoopback = true))
        assertEquals("http://10.0.2.2:3000", ServerUrl.normalize("http://10.0.2.2:3000", allowCleartextLoopback = true))
        assertNull(ServerUrl.normalize("http://ptt.example.com", allowCleartextLoopback = true))
        assertNull(ServerUrl.normalize("ftp://ptt.example.com"))
        assertNull(ServerUrl.normalize("https://user:pw@ptt.example.com"))
        assertNull(ServerUrl.normalize("   "))
        assertEquals("https://ptt.example.com/v1/radio", ServerUrl.radioUrl("https://ptt.example.com"))
    }

    @Test
    fun displayNameRules() {
        assertEquals("Anna", DisplayName.normalize("  Anna "))
        assertNull(DisplayName.normalize("   "))
        assertNull(DisplayName.normalize("A".repeat(33)))
        assertEquals("A".repeat(32), DisplayName.normalize("A".repeat(32)))
        assertNull(DisplayName.normalize("An\u0007na"))
    }

    @Test
    fun inviteRankRule() {
        assertFalse(Role.USER.canCreateInvite(Role.USER))
        assertTrue(Role.MODERATOR.canCreateInvite(Role.USER))
        assertFalse(Role.MODERATOR.canCreateInvite(Role.MODERATOR))
        assertFalse(Role.MODERATOR.canCreateInvite(Role.ADMIN))
        assertEquals(listOf(Role.USER, Role.MODERATOR, Role.ADMIN), Role.ADMIN.creatableRoles())
        assertEquals(listOf(Role.USER), Role.MODERATOR.creatableRoles())
        assertEquals(emptyList<Role>(), Role.USER.creatableRoles())
    }
}
