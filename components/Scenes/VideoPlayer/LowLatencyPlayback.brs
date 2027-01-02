' Opt-in lower live latency: direct Twitch live playback goes through a
' loopback relay that trims the playlists (see LowLatencyRelay). One relay
' serves one Video, so every restart begins near the live edge again.
' Off by default; with the setting off none of this changes the play path.
sub initLowLatencyPlayback()
    m.lowLatencyRelay = invalid
    m.lowLatencyReadyUrl = ""
    m.lowLatencyPending = false
    m.lowLatencyRecovery = false
    m.lowLatencyUnavailable = false
    m.lowLatencyTimer = invalid
    m.lowLatencyPortTurn = 0
end sub

' A new item gets a fresh chance; a failed or refused relay only lasts for the item it hit.
sub resetLowLatencyPlayback()
    stopLowLatencyRelay()
    m.lowLatencyUnavailable = false
end sub

' Relayed: plain https Twitch live links, the same links when the live ad-break fix routes
' them through the built-in server (loopback http, the default), and Enhanced Broadcasting
' streams the built-in splitter serves from the same loopback. Chains:
' Twitch -> ad-fix server -> relay -> player, and Twitch -> splitter -> relay -> player.
' The ad fix owns #EXT-X-DISCONTINUITY-SEQUENCE and the relay keeps it correct for its
' trimmed window (see lowLatencyMedia). An external proxy server, unsplit Enhanced
' Broadcasting and any other http link are left alone.
function lowLatencyEligible() as boolean
    if m.lowLatencyUnavailable then return false
    if m.top.contentRequested = invalid or m.top.content = invalid then return false
    if m.top.contentRequested.contentType <> "LIVE" then return false
    ' Enhanced Broadcasting with no splitter to play it: the player cannot start it at all.
    if m.top.content.isTransmux = true then return false
    url = m.top.content.url
    if GetInterface(url, "ifString") = invalid then return false
    if get_user_setting("playback.lowLatency", "false") <> "true" then return false
    if url.Left(8) = "https://" then return true
    ' The link alone decides: a quality change rebuilds the content node from the request and
    ' the chosen metadata entry, which carry the proxied link but not isProxied.
    if not lowLatencyOurServer(url) then return false
    return isLiveRouted(url) or isSplitRouted(url)
end function

' The only loopback the relay may trust is this app's own built-in server. An external proxy
' is another machine's http, and the Proxy URL setting can name any loopback port, including
' another service on the device.
function lowLatencyOurServer(url as string) as boolean
    if not lowLatencyLoopback(url) then return false
    server = m.global.demuxServer
    if server = invalid then return false
    return url.InStr("http://127.0.0.1:" + server.port.ToStr() + "/") = 0
end function

' True means playContent waits for a fresh relay to report its local URL.
function prepareLowLatencyPlayback(isRecovery as boolean) as boolean
    if m.lowLatencyReadyUrl <> "" then return false
    stopLowLatencyRelay()
    if not lowLatencyEligible() then return false
    m.lowLatencyRelay = CreateObject("roSGNode", "LowLatencyRelay")
    if m.lowLatencyRelay = invalid
        m.lowLatencyUnavailable = true
        return false
    end if
    m.lowLatencyPending = true
    m.lowLatencyRecovery = isRecovery
    ' A restart creates the next relay in the same tick the previous one was asked to
    ' stop, so its port is still bound for up to 250 ms. Start the scan one port along.
    m.lowLatencyPortTurn = (m.lowLatencyPortTurn + 1) mod 10
    m.lowLatencyRelay.firstPort = 49380 + m.lowLatencyPortTurn
    m.lowLatencyRelay.observeField("status", "onLowLatencyStatus")
    m.lowLatencyRelay.sourceUrl = m.top.content.url
    m.lowLatencyRelay.control = "run"
    armLowLatencyTimeout()
    return true
end function

' A relay that never reports would leave a black screen: after 5 s play direct.
sub armLowLatencyTimeout()
    if m.lowLatencyTimer = invalid
        m.lowLatencyTimer = CreateObject("roSGNode", "Timer")
        if m.lowLatencyTimer = invalid then return
        m.lowLatencyTimer.duration = 5
        m.lowLatencyTimer.repeat = false
    end if
    m.lowLatencyTimer.observeField("fire", "onLowLatencyTimeout")
    m.lowLatencyTimer.control = "start"
end sub

sub stopLowLatencyTimeout()
    if m.lowLatencyTimer = invalid then return
    m.lowLatencyTimer.control = "stop"
    m.lowLatencyTimer.unobserveField("fire")
end sub

sub onLowLatencyTimeout()
    resumeLowLatencyAttempt("", "relay timed out")
end sub

' Only the relay playContent is waiting for is applied. A relay that fails
' after serving is left to the player's stall and error recovery.
sub onLowLatencyStatus(event as object)
    if m.lowLatencyRelay = invalid then return
    if not event.getRoSGNode().isSameNode(m.lowLatencyRelay) then return
    status = event.getData()
    if type(status) <> "roAssociativeArray" then return
    if GetInterface(status.url, "ifString") <> invalid
        resumeLowLatencyAttempt(status.url, "")
    else
        failure = "unknown"
        if GetInterface(status.failure, "ifString") <> invalid then failure = status.failure
        resumeLowLatencyAttempt("", failure)
    end if
end sub

' The only way a relay attempt re-enters playContent (status and timeout both end here).
' The latch is m.lowLatencyPending: it is cleared before playContent runs, so a second
' status, a timeout racing a status, or an event queued before teardown finds it cleared
' and returns. A failure also ends relaying for this item (reset on the next item): the
' direct start must not be followed by another relay from a recovery restart, which left
' two players alive ("only one playing instance supported").
sub resumeLowLatencyAttempt(readyUrl as string, failure as string)
    if m.isExiting = true or not m.lowLatencyPending then return
    m.lowLatencyPending = false
    stopLowLatencyTimeout()
    if readyUrl <> ""
        m.lowLatencyReadyUrl = readyUrl
    else
        ? getLogTimestamp(); " [VideoPlayer] Low latency unavailable: "; failure; ", playing direct"
        ' A refused or failed relay will not be retried for this item.
        m.lowLatencyUnavailable = true
        stopLowLatencyRelay()
    end if
    ' playContent resets the reconnect counter, and a recovery caller has already
    ' restored it once around the call that started the relay. Restore it again here
    ' so the deferred start does not hand the attempt cap a fresh budget.
    attempts = m.reconnectAttempts
    playContent(m.lowLatencyRecovery)
    if m.lowLatencyRecovery then m.reconnectAttempts = attempts
end sub

' Roku can report finished when a relayed playlist stops advancing. Unless
' Twitch ended the stream, that is recovered like a stall instead of leaving.
function lowLatencyFinishedEarly() as boolean
    if m.lowLatencyRelay = invalid or m.video = invalid then return false
    return m.video.lowLatency = true and not m.lowLatencyRelay.ended
end function

' Consumes the ready URL: the returned copy plays through the relay, while
' m.top.content keeps the signed Twitch source for refreshes and switches.
function lowLatencyContent(original as object) as object
    url = m.lowLatencyReadyUrl
    m.lowLatencyReadyUrl = ""
    fields = original.getFields()
    fields.Delete("change")
    fields.Delete("focusedChild")
    fields.url = url
    fields.StreamUrls = [url]
    stream = { "quality": true, "bitrate": 0 }
    if type(fields.Streams) = "roArray"
        if fields.Streams.Count() > 0 then stream.Append(fields.Streams[0])
    end if
    stream.url = url
    fields.Streams = [stream]
    playable = CreateObject("roSGNode", "TwitchContentNode")
    playable.setFields(fields)
    return playable
end function

' Not destroyTask: its control = "stop" kills the thread before the run loop closes the
' listening socket, so the port stays bound and the next relay fails to bind it. Asking
' for the stop instead lets the loop exit within 250 ms and close the socket itself.
sub stopLowLatencyRelay()
    stopLowLatencyTimeout()
    if m.lowLatencyRelay <> invalid
        m.lowLatencyRelay.unobserveField("status")
        m.lowLatencyRelay.stopRequested = true
    end if
    m.lowLatencyRelay = invalid
    m.lowLatencyReadyUrl = ""
    m.lowLatencyPending = false
end sub
