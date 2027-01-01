sub handleContent()
    resetLowLatencyPlayback()
    m.PlayVideo = CreateObject("roSGNode", "GetTwitchContent")
    m.PlayVideo.observeField("response", "OnResponse")
    m.PlayVideo.contentRequested = m.top.contentRequested.getFields()
    m.PlayVideo.functionName = "main"
    m.PlayVideo.control = "run"
end sub

sub handleItemSelected()
    if m.rowlist.content = invalid then return
    if m.rowlist.rowItemSelected = invalid then return
    if m.rowlist.rowItemSelected.count() < 2 then return
    selectedRow = m.rowlist.content.getchild(m.rowlist.rowItemSelected[0])
    if selectedRow = invalid then return
    selectedItem = selectedRow.getChild(m.rowlist.rowItemSelected[1])
    if selectedItem = invalid then return
    resetLowLatencyPlayback()
    m.PlayVideo = CreateObject("roSGNode", "GetTwitchContent")
    m.PlayVideo.observeField("response", "OnResponse")
    m.PlayVideo.contentRequested = selectedItem.getFields()
    m.PlayVideo.functionName = "main"
    m.PlayVideo.control = "run"
end sub

sub onResponse()
    ' Back was pressed while the stream was still loading: don't start playback on an exiting player.
    if m.isExiting = true then return
    ' The response field notifies on every write to the node, so playContent changing it
    ' re-fires this observer. Each response node is handled once.
    response = m.PlayVideo.response
    if response <> invalid
        if m.handledResponse <> invalid and m.handledResponse.isSameNode(response) then return
        m.handledResponse = response
    end if
    ' Twitch returned no stream (it ended, or the request failed): return to the previous page.
    if m.PlayVideo.response = invalid
        ? getLogTimestamp(); " [VideoPlayer] No stream from Twitch for "; m.top.contentRequested?.streamerLogin; ", going back"
        showErrorDialog("Unavailable", "Twitch did not return a stream. It may have ended.")
        m.allowBreak = true
        exitPlayer()
        return
    end if
    if m.PlayVideo.response <> invalid and m.PlayVideo.response.contentType = "ERROR"
        ' Display error message to user
        errorTitle = "Error while loading this video"
        errorMessage = "Unable to play this content"

        if m.PlayVideo.response.description <> invalid and m.PlayVideo.response.description <> ""
            errorMessage = m.PlayVideo.response.description
        end if

        if m.PlayVideo.response.errorCode <> invalid
            if m.PlayVideo.response.errorCode = "vod_manifest_restricted"
                errorMessage = "This video is only available to subscribers"
            else if m.PlayVideo.response.errorCode = "vod_manifest_expired"
                errorMessage = "This video has expired and is no longer available"
            else if m.PlayVideo.response.errorCode = "vod_manifest_missing"
                errorMessage = "This video has been deleted"
            end if
        end if

        trackEvent("video_load_error", {
            error_code: m.PlayVideo.response.errorCode,
            error_message: errorMessage,
            streamer_login: m.top.contentRequested?.streamerLogin,
            content_type: m.top.contentRequested?.contentType
        })
        showErrorDialog(errorTitle, errorMessage)
        return
    end if

    m.top.content = m.PlayVideo.response
    m.top.metadata = m.PlayVideo.metadata

    ' Warn before playing Enhanced Broadcasting (transmux) streams
    if m.top.content <> invalid and m.top.content.isTransmux = true
        if m.top.content.isProxied = true
            playContent()
        else
            showTransmuxWarning()
        end if
        return
    end if

    playContent()
end sub

sub taskStateChanged(event as object)
    if type(event) <> "roSGNodeEvent" then return
    state = event.GetData()
    if state = "done" or state = "stop"
        exitPlayer()
    end if
end sub

sub controlChanged()
    control = m.top.control
    if control = "play"
        playContent()
    else if control = "stop"
        exitPlayer()
    end if
end sub

sub initChat()
    if not m.top.chatStarted
        m.top.chatStarted = true
        ' Setting channel starts ChatJob and EmoteJob, so leave it unset when chat is off.
        if not isChatEnabled() then return
        m.chatWindow.channel_id = m.top.contentRequested.streamerId
        ' VODs replay the chat recorded during the broadcast. Must be set before
        ' `channel`, whose onChange starts the jobs.
        if m.top.contentRequested.contentType = "VOD" then m.chatWindow.videoId = m.top.contentRequested.contentId
        m.chatWindow.channel = m.top.contentRequested.streamerLogin
        if get_user_setting("ChatOption", "true") = "true"
            m.chatWindow.visible = true
            m.video.chatIsVisible = m.chatWindow.visible
        else
            m.chatWindow.visible = false
        end if
    end if
end sub

sub onQualityChangeRequested()
    if m.top.metadata = invalid or m.video = invalid then return
    requestedIndex = m.video.qualityChangeRequest
    if requestedIndex < 0 or requestedIndex >= m.top.metadata.count() then return

    isLive = (m.top.contentRequested.contentType = "LIVE")
    previousContent = m.top.content
    ' Where the viewer actually is, read before the player is torn down.
    resumeOverride = -1
    if not isLive then resumeOverride = Int(m.video.position)

    new_content = CreateObject("roSGNode", "TwitchContentNode")
    requestFields = m.top.contentRequested.getFields()
    ' Strip internal SceneGraph fields that leak through getFields(), as
    ' GetTwitchContent does: setting them warns with a type mismatch.
    requestFields.delete("change")
    requestFields.delete("focusedChild")
    new_content.setFields(requestFields) ' Preserve original request fields
    new_content.setFields(m.top.metadata[requestedIndex]) ' Apply new quality fields
    ' The metadata entry carries StreamUrls but no `url`; mirror what
    ' GetTwitchContent does when it first builds the content node.
    selected = m.top.metadata[requestedIndex]
    if selected.StreamUrls <> invalid and selected.StreamUrls.count() > 0
        new_content.url = selected.StreamUrls[0]
    end if
    ' Muted ranges belong to the VOD, not to the variant, and are not in metadata.
    if previousContent <> invalid and previousContent.mutedSegments <> invalid
        new_content.mutedSegments = previousContent.mutedSegments
    end if

    m.top.content = new_content ' Update the main content node for VideoPlayer
    m.allowBreak = false
    exitPlayer() ' This will clean up the old video
    playContent(false, resumeOverride)
    m.allowBreak = true
end sub

' The in-player Lower latency row has already written playback.lowLatency. The link is
' unchanged; only the play path differs, so restart on it and let prepareLowLatencyPlayback
' start or skip the relay. isRecovery stays false: this is a user action, like a quality
' change. Clearing m.lowLatencyUnavailable gives a relay that failed earlier a fresh try.
sub onLowLatencyToggled(event as object)
    if event.getData() <> true or m.video = invalid then return
    m.video.lowLatencyToggled = false
    m.allowBreak = false
    exitPlayer()
    m.lowLatencyUnavailable = false
    playContent(false)
    m.allowBreak = true
end sub

function FormatSeconds(seconds as integer) as string
    if seconds < 10
        return "0" + seconds.toStr()
    else
        return seconds.toStr()
    end if
end function

' isRecovery=true is set by internal recovery paths (watchdog reconnect,
' error-driven retryPlayback). It tells the freshly-created StitchVideo node
' to skip its startup live-edge seek so we don't immediately re-anchor at the
' live edge after a stall — which would shrink buffer headroom and feed the
' next stall. User-initiated entry points (first open, re-open, quality
' change) leave isRecovery=false so they get the low-latency seek.
' resumeSeconds: when >= 0, start a VOD/clip at exactly this position instead
' of working one out from bookmarks. A quality switch passes the position the
' viewer was actually at, which the bookmark logic cannot express: it only ever
' moves the resume point forward, so a viewer who rewound would jump ahead.
sub playContent(isRecovery = false as boolean, resumeOverride = -1 as integer)
    ' Reset reconnect/watchdog state on every (re)start so stale values
    ' from a prior playback session don't cause false triggers.
    m.isExiting = false
    m.lastGoodPosition = invalid
    m.stallSeconds = 0
    m.reconnectAttempts = 0
    m.liveFailuresAtStart = 0
    if m.global.demuxServer <> invalid then m.liveFailuresAtStart = m.global.demuxServer.liveFailures

    ' Reset buffering state so stale timers from prior attempts don't persist
    m.bufferStartTime = 0
    m.lastBufferState = ""
    if m.bufferCheckTimer <> invalid
        m.bufferCheckTimer.control = "stop"
        m.bufferCheckTimer.unobserveField("fire")
        m.bufferCheckTimer = invalid
    end if

    ' Stamp when this playback attempt started (used for grace period)
    m.playbackInitTime = CreateObject("roTimeSpan")
    m.playbackInitTime.Mark()

    ' Opt-in lower latency: wait for the relay's local URL, then re-enter here.
    if prepareLowLatencyPlayback(isRecovery) then return

    ' Only run user-facing side effects on user-initiated plays — internal
    ' reconnects (m.allowBreak = false) must not re-add the stream to the
    ' recently-watched history.
    if m.allowBreak and m.top.contentRequested <> invalid
        ' Record to recently watched history (LIVE and VOD; skip clips)
        contentType = m.top.contentRequested.contentType
        if contentType = "LIVE" or contentType = "VOD"
            streamerLogin = m.top.contentRequested.streamerLogin
            if streamerLogin <> invalid and streamerLogin <> ""
                rwTask = CreateObject("roSGNode", "RW_AddTask")
                rwTask.entry = {
                    login: streamerLogin,
                    displayName: m.top.contentRequested.streamerDisplayName,
                    iconUrl: m.top.contentRequested.streamerProfileImageUrl
                }
                rwTask.control = "run"
            end if
        end if
    end if

    ' Clean up existing video node and its observers
    if m.video <> invalid
        m.video.unobserveField("toggleChat")
        m.video.unobserveField("QualityChangeRequestFlag")
        m.video.unobserveField("lowLatencyToggled")
        m.video.unobserveField("qualityChangeRequest")
        m.video.unobserveField("position")
        m.video.unobserveField("state")
        m.video.unobserveField("duration")
        m.video.unobserveField("back") ' CustomVideo specific

        ' Release the media player before the next node plays: a node left in state=error keeps it,
        ' and the new one then fails with code -5 "only one playing instance supported".
        m.video.control = "stop"
        m.video.content = invalid
        m.top.removeChild(m.video)
        m.video = invalid
    end if

    isLiveContent = (m.top.contentRequested.contentType = "LIVE")
    isClipContent = (m.top.contentRequested.contentType = "CLIP")

    quality_options = []
    if m.top.metadata <> invalid
        for each quality_option in m.top.metadata
            quality_options.push(quality_option.qualityID)
        end for
    end if
    if isLiveContent
        m.video = m.top.CreateChild("StitchVideo")
        ' StitchVideo will observe its own selectedQuality field
    else
        m.video = m.top.CreateChild("CustomVideo")
    end if
    m.video.qualityOptions = quality_options

    httpAgent = CreateObject("roHttpAgent")
    httpAgent.setCertificatesFile("common:/certs/ca-bundle.crt")
    httpAgent.InitClientCertificates()
    httpAgent.enableCookies()

    if isClipContent
        httpAgent.addheader("Accept", "video/mp4,video/webm,video/*,*/*")
        httpAgent.addheader("Accept-Encoding", "identity")
        httpAgent.addheader("Accept-Language", "en-US,en;q=0.9")
        httpAgent.addheader("Cache-Control", "no-cache")
        httpAgent.addheader("Connection", "keep-alive")
        httpAgent.addheader("DNT", "1")
        httpAgent.addheader("Origin", "https://www.twitch.tv")
        httpAgent.addheader("Pragma", "no-cache")
        httpAgent.addheader("Referer", "https://www.twitch.tv/")
        httpAgent.addheader("Sec-Ch-Ua", chr(34) + "Not_A Brand" + chr(34) + ";v=" + chr(34) + "8" + chr(34) + ", " + chr(34) + "Chromium" + chr(34) + ";v=" + chr(34) + "120" + chr(34) + ", " + chr(34) + "Google Chrome" + chr(34) + ";v=" + chr(34) + "120" + chr(34))
        httpAgent.addheader("Sec-Ch-Ua-Mobile", "?0")
        httpAgent.addheader("Sec-Ch-Ua-Platform", chr(34) + "Windows" + chr(34))
        httpAgent.addheader("Sec-Fetch-Dest", "video")
        httpAgent.addheader("Sec-Fetch-Mode", "cors")
        httpAgent.addheader("Sec-Fetch-Site", "cross-site")
        httpAgent.addheader("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
        httpAgent.addheader("Client-ID", "kimne78kx3ncx6brgo4mv6wki5h1ko")
        authToken = get_user_setting("access_token", "")
        if authToken <> ""
            httpAgent.addheader("Authorization", "Bearer " + authToken)
        end if
    else ' Live/VOD
        httpAgent.addheader("Accept", "*/*")
        httpAgent.addheader("Origin", "https://android.tv.twitch.tv")
        httpAgent.addheader("Referer", "https://android.tv.twitch.tv/")
        httpAgent.addheader("User-Agent", "Mozilla/5.0 (SMART-TV; LINUX; Tizen 6.0) AppleWebKit/537.36 (KHTML, like Gecko) 85.0.4183.93/6.0 TV Safari/537.36")
        httpAgent.addheader("Client-ID", "kimne78kx3ncx6brgo4mv6wki5h1ko")
    end if
    m.video.setHttpAgent(httpAgent)

    m.video.notificationInterval = 0.5 ' fire position/bufferingStatus every 500ms

    ' Add observers to the new video node
    m.video.observeField("toggleChat", "onToggleChat")
    m.video.observeField("QualityChangeRequestFlag", "onQualityChangeRequested")
    if isLiveContent then m.video.observeField("lowLatencyToggled", "onLowLatencyToggled")
    if not isLiveContent
        m.video.observeField("back", "onVideoBack") ' CustomVideo specific
    end if
    m.video.observeField("position", "onPositionChanged")
    m.video.observeField("state", "onVideoStateChange")
    m.video.observeField("duration", "onDurationChanged")

    ' A recovery retry builds a fresh video node with the full-width timeline.
    ' initChat() returns early on chatStarted and visibility has not changed,
    ' so nothing else would tell the new node that chat is open.
    if m.chatWindow <> invalid and m.chatWindow.visible then onChatVisibilityChange()

    videoBookmarks = get_user_setting("VideoBookmarks", "")
    m.video.video_type = m.top.contentRequested.contentType
    m.video.video_id = m.top.contentRequested.contentId

    if videoBookmarks <> ""
        m.video.videoBookmarks = ParseJSON(videoBookmarks)
    else
        m.video.videoBookmarks = {}
    end if

    contentNodeToPlay = m.top.content ' This is the TwitchContentNode
    lowLatency = false
    if isLiveContent and m.lowLatencyReadyUrl <> ""
        contentNodeToPlay = lowLatencyContent(contentNodeToPlay)
        lowLatency = true
    end if
    if contentNodeToPlay <> invalid
        if isLiveContent
            contentNodeToPlay.ignoreStreamErrors = false ' Important for HLS error reporting
            contentNodeToPlay.switchingStrategy = "full-adaptation"
            ' Hint to start at the live edge. Roku clips this to the current
            ' availability window. Empirically lands the stream ~30-40s behind
            ' live on first frame; StitchVideo's startup seek (~3s after
            ' state=playing) brings the steady-state latency down to ~23s.
            '
            ' We tried negative PlayStart values per the OS 8.0 docs claim
            ' ("supports negative PlayStart values... start playbacks distanced
            ' from the edge of the live stream") with PlayStart=-2; on Twitch
            ' HLS we measured no difference vs the int32-max approach. See
            ' the PlayStart investigation handover for follow-up work.
            '
            ' https://developer.roku.com/dev/docs/specs/media (live edge spec)
            contentNodeToPlay.PlayStart = 2147483647
        else if isClipContent
            contentNodeToPlay.ignoreStreamErrors = true
            contentNodeToPlay.switchingStrategy = "no-adaptation"
            contentNodeToPlay.enableTrickPlay = false
        else ' VOD
            contentNodeToPlay.ignoreStreamErrors = true ' Or false, depending on desired strictness
            contentNodeToPlay.switchingStrategy = "full-adaptation" ' Typically ABR for VODs
        end if

        ' Invariant: m.video is a fresh StitchVideo node here. exitPlayer()
        ' tears down the previous instance, so this assignment runs on a
        ' newly created node with init() defaults (startupSeekFired=false,
        ' recentSeekTimestamp=0). Do NOT optimize this path to reuse an
        ' existing m.video across reconnects without also explicitly
        ' resetting those latches — otherwise the startup seek will be
        ' suppressed on the new stream.
        '
        ' On recovery paths (watchdog reconnect / error retry) mark the new
        ' node so it skips the startup live-edge seek. Must be set BEFORE the
        ' content assignment because state=playing can race through quickly
        ' after content is applied, and the gate is checked in
        ' StitchVideo's onVideoStateChange.
        if isLiveContent and isRecovery
            m.video.suppressStartupSeek = true
        end if

        ' Resume VODs/clips where the viewer left off. This must be PlayStart on
        ' the content node, set before the content is assigned: a seek issued
        ' while the player is not yet playing is discarded.
        '
        ' On a recovery retry of the same VOD, the position reached in this
        ' session wins over the persisted bookmark. saveVideoBookmark() only
        ' pushes to Twitch, so the local copy lags by up to 20s and can be
        ' hundreds of seconds stale; without this the retry rewinds.
        if m.lastVodId = invalid
            m.lastVodId = ""
            m.lastVodPosition = 0
        end if
        if not isLiveContent and m.video.video_id <> ""
            resumeSeconds = 0
            if m.video.videoBookmarks.DoesExist(m.video.video_id)
                resumeSeconds = Val(m.video.videoBookmarks[m.video.video_id])
            end if
            ' A position Twitch saved after the local one (e.g. watched on the web) wins; Home's Continue Watching passes it.
            requested = m.top.contentRequested
            if not isRecovery and requested.resumePosition > 0
                localAt = invalid
                rawTimes = get_user_setting("VideoBookmarkTimes", "")
                if rawTimes <> "" then localAt = ParseJSON(rawTimes)?[m.video.video_id]
                if localAt = invalid or requested.resumeAt > localAt then resumeSeconds = requested.resumePosition
            end if
            if isRecovery and m.lastVodId = m.video.video_id and m.lastVodPosition > resumeSeconds
                resumeSeconds = m.lastVodPosition
            end if
            ' An explicit position wins over everything above, including 0.
            if resumeOverride >= 0 then resumeSeconds = resumeOverride
            if resumeSeconds > 0
                contentNodeToPlay.PlayStart = resumeSeconds
            end if
        end if

        if isLiveContent then m.video.lowLatency = lowLatency
        m.video.content = contentNodeToPlay
        if not isLiveContent then m.video.mutedSegments = contentNodeToPlay.mutedSegments

        if contentNodeToPlay.streamerProfileImageUrl <> invalid
            m.video.channelAvatar = contentNodeToPlay.streamerProfileImageUrl
        end if
        if contentNodeToPlay.streamerDisplayName <> invalid
            m.video.channelUsername = contentNodeToPlay.streamerDisplayName
        end if
        if contentNodeToPlay.contentTitle <> invalid
            m.video.videoTitle = contentNodeToPlay.contentTitle
        end if

        m.video.visible = false ' Make visible after PlayerTask starts if needed

        m.PlayerTask = CreateObject("roSGNode", "PlayerTask")
        m.PlayerTask.observeField("state", "taskStateChanged")
        m.PlayerTask.video = m.video
        m.PlayerTask.control = "RUN"

        if isLiveContent or m.top.contentRequested.contentType = "VOD"
            initChat()
        end if
    end if
end sub

sub exitPlayer()
    ' If allowBreak is true, this is a real user/back exit. During internal
    ' reconnects we set allowBreak=false before calling exitPlayer().
    if m.allowBreak
        m.isExiting = true
        closeChatOffNotice()
        ' Stop chat immediately so the IRC connection and ChatJob task are
        ' released before the scene tears down, regardless of chat visibility.
        if m.chatWindow <> invalid
            m.chatWindow.callFunc("stopJobs")
        end if
    end if

    m.sameLinkPending = false

    ' Stop watchdog/reconnect timers and clean up any in-flight reconnect task
    if m.watchdogTimer <> invalid
        m.watchdogTimer.control = "stop"
    end if
    if m.reconnectTimer <> invalid
        m.reconnectTimer.control = "stop"
        m.reconnectTimer = invalid
    end if
    if m.retryTimer <> invalid
        m.retryTimer.control = "stop"
        m.retryTimer.unobserveField("fire")
        m.retryTimer = invalid
    end if
    cleanupReconnectTask()

    if m.video <> invalid
        m.video.unobserveField("toggleChat")
        m.video.unobserveField("QualityChangeRequestFlag")
        if m.video.isSubtype("StitchVideo")
            m.video.unobserveField("lowLatencyToggled")
        end if
        if m.video.isSubtype("CustomVideo")
            m.video.unobserveField("back")
        end if
        m.video.unobserveField("position")
        m.video.unobserveField("state")
        m.video.unobserveField("duration")

        m.video.control = "stop"
        m.video.visible = false
    end if

    m.PlayerTask = destroyTask(m.PlayerTask, "state")
    m.liveCheckTask = destroyTask(m.liveCheckTask, "response")
    stopLowLatencyRelay()
    if m.splitter <> invalid
        m.splitter.unobserveField("ready")
        m.splitter.unobserveField("state")
        m.splitter = invalid
    end if

    if m.allowBreak
        m.top.state = "done"
        m.top.backpressed = true ' Ensure this signals back correctly
    end if
end sub

function onKeyEvent(key, press) as boolean
    if press
        if key = "back"
            m.allowBreak = true ' Ensure exitPlayer signals upwards
            exitPlayer()
            return true
        end if
    end if
    return false ' Let child video component (StitchVideo/CustomVideo) handle other keys
end function

sub init()
    m.chatWindow = m.top.findNode("chat")
    if m.chatWindow <> invalid
        m.chatWindow.fontSize = get_user_setting("ChatFontSize")
        m.chatWindow.observeField("visible", "onChatVisibilityChange")
    end if
    m.allowBreak = true ' Default to allowing break unless in quality change
    initLowLatencyPlayback()

    ' Initialize error handler
    m.errorHandler = CreateObject("roSGNode", "VideoErrorHandler")
    m.bufferCheckTimer = invalid
    m.lastBufferState = ""
    m.bufferStartTime = 0

    ' ===== Robust LIVE stall watchdog / reconnect =====
    ' Detects the common Twitch post-ad freeze where state stays "playing"
    ' but position stops advancing. When detected, it re-fetches the Twitch
    ' playlist/auth (GetTwitchContent) and restarts playback with backoff.
    m.isExiting = false
    m.reconnectAttempts = 0
    m.maxReconnectAttempts = 6
    m.reconnectCooldownSec = 45
    m.lastReconnectSuccessSec = 0
    m.sameLinkRestartSec = 0 ' when we last restarted on the current stream link
    m.sameLinkPending = false ' true from a same-link restart until playback moves again
    m.reconnectReason = ""
    m.lastGoodPosition = invalid
    m.stallSeconds = 0
    m.reconnectTimer = invalid
    m.retryTimer = invalid
    m.liveCheckTask = invalid
    m.restartIfLive = false
    m.playbackInitTime = invalid ' tracks when current playback attempt started

    m.watchdogTimer = CreateObject("roSGNode", "Timer")
    m.watchdogTimer.repeat = true
    m.watchdogTimer.duration = 2 ' seconds
    m.watchdogTimer.observeField("fire", "onWatchdogFire")
end sub

function isChatEnabled() as boolean
    return get_user_setting("chat.enabled", "true") <> "false"
end function

sub showChatOffNotice()
    dialog = CreateObject("roSGNode", "Dialog")
    dialog.title = tr("Chat is off")
    dialog.message = tr("Chat is turned off in Settings.")
    dialog.buttons = [tr("OK")]
    ' OK and Back both end here (Back closes the dialog without a buttonSelected)
    dialog.observeField("buttonSelected", "closeChatOffNotice")
    dialog.observeField("wasClosed", "closeChatOffNotice")
    m.chatOffDialog = dialog
    scene = m.top.getScene()
    if scene <> invalid then scene.dialog = dialog
end sub

sub closeChatOffNotice()
    if m.chatOffDialog = invalid then return
    m.chatOffDialog.unobserveField("buttonSelected")
    m.chatOffDialog.unobserveField("wasClosed")
    m.chatOffDialog.close = true
    scene = m.top.getScene()
    if scene <> invalid and scene.dialog <> invalid and scene.dialog.isSameNode(m.chatOffDialog) then scene.dialog = invalid
    m.chatOffDialog = invalid
end sub

sub onToggleChat()
    if m.video.toggleChat = true ' Check the field on the video component
        if not isChatEnabled()
            showChatOffNotice()
        else if m.chatWindow <> invalid
            m.chatWindow.visible = not m.chatWindow.visible
            m.video.chatIsVisible = m.chatWindow.visible ' Update video component's knowledge
        end if
        m.video.toggleChat = false ' Reset the flag on the video component
    end if
end sub

sub onChatVisibilityChange()
    if m.chatWindow <> invalid and m.video <> invalid
        screenWidth = m.global.constants.screenWidth
        screenHeight = m.global.constants.screenHeight
        chatWidth = 320
        if m.chatWindow.visible
            m.chatWindow.translation = [screenWidth - chatWidth, 0] ' Position chat on the right
            m.chatWindow.height = screenHeight ' Full height
            m.chatWindow.width = chatWidth

            m.video.width = screenWidth - chatWidth ' Video width adjusted
            m.video.height = screenHeight ' Video full height
            m.video.translation = [0, 0] ' Video on the left
            m.video.chatIsVisible = true
        else
            m.video.width = screenWidth ' Video full width
            m.video.height = screenHeight
            m.video.translation = [0, 0]
            m.video.chatIsVisible = false
        end if
    end if
end sub

' Placeholder for onPositionChanged, onVideoStateChange, onVideoError, onDurationChanged
' These are observed on m.video, but their handlers can be minimal here if
' StitchVideo/CustomVideo handle their own UI updates based on these.
' However, some global actions might be needed here.

sub onPositionChanged()
    ' This is observed on m.video.
    ' StitchVideo/CustomVideo have their own onPositionChange for UI.
    ' Can be used for global logic if needed, e.g. global bookmarking not tied to UI.

    ' LIVE watchdog: keep track of forward progress (post-ad freezes often stop position)
    if m.video <> invalid and m.top.contentRequested <> invalid and m.top.contentRequested.contentType = "LIVE"
        if m.lastGoodPosition = invalid
            m.lastGoodPosition = m.video.position
            m.stallSeconds = 0
        else if m.video.position > m.lastGoodPosition
            m.lastGoodPosition = m.video.position
            m.stallSeconds = 0
            if m.sameLinkPending
                ' The same-link restart really recovered: close this stall episode.
                m.sameLinkPending = false
                m.reconnectAttempts = 0
            end if
            ' The picture moved again: a pending "is it still live" answer is stale, drop it.
            if m.liveCheckTask <> invalid
                m.liveCheckTask = destroyTask(m.liveCheckTask, "response")
                m.restartIfLive = false
            end if
        end if
    else if m.video <> invalid and m.video.video_id <> ""
        ' VOD/clip: remember where we are so a recovery retry resumes here
        ' instead of rewinding to the last bookmark pushed to Twitch.
        m.lastVodId = m.video.video_id
        m.lastVodPosition = m.video.position
        ' Pace the VOD chat replay
        if m.chatWindow <> invalid then m.chatWindow.position = m.video.position
    end if

end sub

sub onVideoStateChange()
    if m.video = invalid then return

    ' Handle buffering states
    if m.video.state = "buffering"
        handleBufferingState()
    else if m.lastBufferState = "buffering" and m.video.state = "playing"
        ' Recovered from buffering — cancel all pending retry/buffer timers
        m.errorHandler.callFunc("resetErrorState")
        if m.bufferCheckTimer <> invalid
            m.bufferCheckTimer.control = "stop"
            m.bufferCheckTimer.unobserveField("fire")
            m.bufferCheckTimer = invalid
        end if
        if m.retryTimer <> invalid
            m.retryTimer.control = "stop"
            m.retryTimer.unobserveField("fire")
            m.retryTimer = invalid
        end if
    end if

    m.lastBufferState = m.video.state

    ' Start/stop LIVE watchdog based on video state (single decision point)
    if m.top.contentRequested <> invalid and m.top.contentRequested.contentType = "LIVE" and m.watchdogTimer <> invalid
        if m.video.state = "playing"
            if m.lastGoodPosition = invalid then m.lastGoodPosition = m.video.position
            m.stallSeconds = 0
            m.watchdogTimer.control = "start"
        else
            m.watchdogTimer.control = "stop"
        end if
    end if

    if m.sameLinkPending and (m.video.state = "finished" or m.video.state = "error") and m.top.contentRequested <> invalid and m.top.contentRequested.contentType = "LIVE"
        ' The aged link failed right after the same-link restart (stale playlist,
        ' proxied 401/403 turned into 502, ...). No grace period: fetch a new link,
        ' counted against the reconnect cap. A 970 decode error still exits below.
        errorStr = m.video.errorStr
        if errorStr = invalid then errorStr = ""
        if errorStr.InStr("buffer:loop:demux") = -1 and errorStr.InStr("970") = -1
            ? getLogTimestamp(); " [VideoPlayer] Same-link restart ended in state="; m.video.state; " code="; m.video.errorCode; " — fetching a new link"
            m.sameLinkPending = false
            beginLiveReconnect("same_link_failed")
            return
        end if
    end if

    if m.video.state = "finished" and m.allowBreak and lowLatencyFinishedEarly()
        ' The relayed playlist stopped advancing: reconnect, and play direct this time.
        m.lowLatencyUnavailable = true
        beginLiveReconnect("relay_finished")
    else if m.video.state = "finished" and m.allowBreak
        exitPlayer()
    else if m.video.state = "error"
        ' Log the raw error immediately for debugging visibility
        ? getLogTimestamp(); " [VideoPlayer] video.state=error — code="; m.video.errorCode; " msg="; m.video.errorStr
        if fallbackToDirectLive("error") then return

        ' Grace period: within the first 5 seconds of a fresh playback attempt,
        ' Roku's engine often fires a transient error on the initial segment fetch
        ' (CDN 302, auth pre-check, etc.) and then self-recovers on the next segment.
        ' Skip our retry machinery for non-fatal errors during this window.
        elapsedMs = 999999
        if m.playbackInitTime <> invalid
            elapsedMs = m.playbackInitTime.TotalMilliseconds()
        end if

        errorCode = m.video.errorCode
        errorMsg = m.video.errorStr
        if errorMsg = invalid then errorMsg = ""

        ' Enhanced Broadcasting / codec error — Roku cannot decode this stream at all.
        ' Exit silently: no dialog, no retry loop.
        if errorMsg.InStr("buffer:loop:demux") > -1 or errorMsg.InStr("970") > -1
            m.allowBreak = true
            exitPlayer()
            return
        end if

        ' Classify as fatal immediately (don't wait): auth errors
        isFatalError = false
        if errorCode = 401 or errorCode = 403 or errorCode = 404
            isFatalError = true
        end if

        if isFatalError or elapsedMs > 5000
            handleStreamError(errorMsg)
        else
            ? getLogTimestamp(); " [VideoPlayer] Transient error within grace period ("; elapsedMs; "ms) — letting Roku self-recover"
        end if
    end if
end sub

sub handleStreamError(errorStr = invalid as dynamic)
    if m.errorHandler = invalid
        m.errorHandler = CreateObject("roSGNode", "VideoErrorHandler")
    end if

    errorCode = m.video.errorCode
    errorMessage = errorStr
    if errorMessage = invalid then errorMessage = m.video.errorStr
    if errorMessage = invalid then errorMessage = "Unknown error"

    ' Get error classification for user-friendly messages
    errorType = m.errorHandler.callFunc("classifyError", errorCode, errorMessage)

    trackEvent("video_error", {
        error_code: errorCode,
        error_message: errorMessage,
        error_type: errorType,
        streamer_login: m.top.contentRequested?.streamerLogin,
        content_type: m.top.contentRequested?.contentType
    })

    recovery = m.errorHandler.callFunc("handleVideoError", errorCode, errorMessage, m.video, m.top.contentRequested)

    if recovery.shouldRetry
        if recovery.action = "retry"
            ? getLogTimestamp(); " [VideoPlayer] Retry action with delay: "; recovery.delay; " errorCode="; errorCode; " errorMsg="; errorMessage
            showTemporaryMessage("Reconnecting...")

            ' Cancel any in-flight retry timer before creating a new one
            if m.retryTimer <> invalid
                m.retryTimer.control = "stop"
                m.retryTimer.unobserveField("fire")
                m.retryTimer = invalid
            end if
            m.retryTimer = CreateObject("roSGNode", "Timer")
            m.retryTimer.duration = recovery.delay / 1000
            m.retryTimer.repeat = false
            m.retryTimer.observeField("fire", "retryPlayback")
            m.retryTimer.control = "start"

        else if recovery.action = "change_quality" and recovery.newContent <> invalid
            ' Show quality change message
            showTemporaryMessage("Switching to lower quality...")

            ' Switch to different quality
            m.video.qualityChangeRequest = recovery.newContent.qualityID
            onQualityChangeRequested()

        else if recovery.action = "refresh_auth"
            ' Show auth message
            showTemporaryMessage("Refreshing authentication...")

            ' Refresh authentication and retry
            refreshAuthAndRetry()

        else if recovery.action = "force_lower_quality"
            ' Show quality message
            showTemporaryMessage("Adjusting quality for better playback...")

            ' Force switch to lowest available quality
            if m.video.qualityOptions <> invalid and m.video.qualityOptions.count() > 0
                lowestQuality = m.video.qualityOptions[m.video.qualityOptions.count() - 1]
                m.video.qualityChangeRequest = lowestQuality
                onQualityChangeRequested()
            end if
        else if recovery.action = "fail_immediately"
            ' Get user-friendly error message
            errorInfo = m.errorHandler.callFunc("getUserFriendlyErrorMessage", errorCode, errorType)
            showErrorDialog(errorInfo.title, errorInfo.message + Chr(10) + Chr(10) + "Suggestion: " + errorInfo.suggestion)
            exitPlayer()
        end if
    else
        if m.errorHandler.callFunc("shouldGiveUp")
            ' Get user-friendly error message for final failure
            errorInfo = m.errorHandler.callFunc("getUserFriendlyErrorMessage", errorCode, errorType)
            showErrorDialog(errorInfo.title, errorInfo.message)
            exitPlayer()
        end if
    end if
end sub

sub handleBufferingState()
    if m.bufferStartTime = 0
        m.bufferStartTime = CreateObject("roDateTime").AsSeconds()
    end if

    ' Check for excessive buffering
    currentTime = CreateObject("roDateTime").AsSeconds()
    bufferDuration = currentTime - m.bufferStartTime

    if bufferDuration > 10 ' More than 10 seconds of buffering
        recovery = m.errorHandler.callFunc("handleBufferStall", m.video)

        if recovery.shouldRecover
            if recovery.action = "reduce_quality"
                ' Switch to lower quality
                lowerQuality = findLowerQuality()
                if lowerQuality <> invalid
                    m.video.qualityChangeRequest = lowerQuality
                    onQualityChangeRequested()
                end if
            end if
        end if

        m.bufferStartTime = 0 ' Reset timer
    end if

    ' Start a timer to check for stuck buffering.
    ' 25s gives Twitch CDN enough time for initial segment delivery on busy streams.
    if m.bufferCheckTimer = invalid
        m.bufferCheckTimer = CreateObject("roSGNode", "Timer")
        m.bufferCheckTimer.duration = 25
        m.bufferCheckTimer.repeat = false
        m.bufferCheckTimer.observeField("fire", "onBufferTimeout")
        m.bufferCheckTimer.control = "start"
    end if
end sub

sub onBufferTimeout()
    m.bufferCheckTimer = invalid
    if m.video = invalid then return
    if m.video.state <> "buffering" then return
    ' LIVE streams stall 15-20s waiting for the CDN segment to be produced — normal.
    ' Let Roku self-recover; don't force an error retry.
    if m.top.contentRequested <> invalid and m.top.contentRequested.contentType = "LIVE" then return
    handleStreamError()
end sub

' ===== LIVE stall watchdog / reconnect =====
sub onWatchdogFire()
    if m.isExiting = true then return
    if m.video = invalid or m.top.contentRequested = invalid then return
    if m.top.contentRequested.contentType <> "LIVE" then return
    if m.video.state <> "playing" then return

    nowSec = CreateObject("roDateTime").AsSeconds()

    ' Cooldown after a successful reconnect to avoid immediate re-triggers while Twitch stabilizes
    if m.lastReconnectSuccessSec <> 0 and (nowSec - m.lastReconnectSuccessSec) < m.reconnectCooldownSec
        return
    end if

    ' Cooldown after an app-initiated seek to live edge. StitchVideo issues
    ' seek=999999 to anchor at the live edge; the player freezes position
    ' for ~5-15s while re-buffering near the new live position (longer on
    ' slower networks / 1080p60). Without this guard the watchdog mistakes
    ' that freeze for a real stall and triggers a full reconnect, which
    ' actively undoes the live-edge correction. 20s gives Roku enough time
    ' to fully restabilize even on slow networks before re-engaging.
    if m.video.recentSeekTimestamp <> 0 and (nowSec - m.video.recentSeekTimestamp) < 20
        ' Reset position tracking so the moment cooldown ends we start fresh.
        m.lastGoodPosition = invalid
        m.stallSeconds = 0
        return
    end if

    ' If position advanced, reset stall tracking
    if m.lastGoodPosition = invalid
        m.lastGoodPosition = m.video.position
        m.stallSeconds = 0
        return
    end if

    ' Position moved either way. Backward means a quality switch, reconnect,
    ' or the 2147483647 PlayStart placeholder was captured: track fresh.
    if m.video.position <> m.lastGoodPosition
        m.lastGoodPosition = m.video.position
        m.stallSeconds = 0
        return
    end if

    ' Position didn't advance since last tick
    m.stallSeconds = m.stallSeconds + 2
    ' Four seconds frozen: quietly ask Twitch whether the stream is still live.
    if m.stallSeconds = 4 then checkStillLive(false)

    ' Common post-ad freeze: state remains "playing" but position is stuck.
    ' 16s threshold derived from worst-case legitimate near-live freezes:
    '   - late CDN segment: ~4-5s (one EXT-X-TARGETDURATION + jitter)
    '   - ABR quality switch re-buffer: ~6s
    '   - ad-stitch transition without state change: up to ~10s
    ' This gives ~60% headroom over the worst legitimate case while still
    ' recovering fast enough that the user sees "Reconnecting..." before
    ' they hit Back. Was 8s in v2.5.0 which was too aggressive near the
    ' tighter ~20s live edge introduced by the startup seek.
    '
    ' Tick granularity is 2s (m.watchdogTimer.duration), so `>= 16` fires
    ' on the 8th non-advancing tick (m.stallSeconds = 0,2,...,14,16) —
    ' i.e. exactly 16 wall-clock seconds.
    if m.stallSeconds >= 16
        ? getLogTimestamp(); " [VideoPlayer] LIVE stall detected (pos="; m.video.position; "). Reconnecting..."
        ' Restarting a stream that has ended loops or kills the app, so ask Twitch first,
        ' but stop waiting for an answer after 8 s so a hung request can't block recovery.
        if m.stallSeconds >= 24 and m.liveCheckTask <> invalid
            m.liveCheckTask = destroyTask(m.liveCheckTask, "response")
            m.restartIfLive = false
            beginLiveReconnect("stall")
        else
            checkStillLive(true)
        end if
    end if
end sub

' Asks Twitch whether this streamer is still live. Only an explicit "offline" answer
' ends playback; a failed or empty answer (network blip) is ignored. restartIfLive
' makes a live/unknown answer start the normal stall reconnect.
sub checkStillLive(restartIfLive as boolean)
    if restartIfLive then m.restartIfLive = true
    if m.liveCheckTask <> invalid then return
    login = m.top.contentRequested?.streamerLogin
    if login = invalid or login = ""
        if m.restartIfLive
            m.restartIfLive = false
            beginLiveReconnect("stall")
        end if
        return
    end if
    m.liveCheckTask = createApiTask("getLiveStatusForLogins", "onLiveCheck", { params: { logins: [login] } })
end sub

sub onLiveCheck()
    if m.liveCheckTask = invalid then return
    rsp = m.liveCheckTask.response
    m.liveCheckTask = destroyTask(m.liveCheckTask, "response")
    restart = m.restartIfLive = true
    m.restartIfLive = false
    if m.isExiting = true then return
    login = LCase(m.top.contentRequested.streamerLogin)
    if rsp <> invalid and rsp.DoesExist(login) and rsp[login] = false
        ? getLogTimestamp(); " [VideoPlayer] Twitch says "; login; " is offline, going back"
        showErrorDialog("Stream ended", m.top.contentRequested.streamerLogin + " is no longer live.")
        m.allowBreak = true
        exitPlayer()
        return
    end if
    ' Live, or Twitch did not answer: restart as usual, unless the picture moved again meanwhile.
    if restart and m.stallSeconds >= 16 then beginLiveReconnect("stall")
end sub

sub beginLiveReconnect(reason as string)
    if m.isExiting = true then return

    ' If a reconnect is already scheduled/in-flight, don't stack them
    if m.reconnectTimer <> invalid then return

    if fallbackToDirectLive(reason) then return

    m.reconnectReason = reason
    m.reconnectAttempts = m.reconnectAttempts + 1
    if m.reconnectAttempts > m.maxReconnectAttempts
        showErrorDialog("Stream frozen", "Twitch playback froze after an ad and could not be recovered.")
        m.allowBreak = true
        exitPlayer()
        return
    end if

    ' Exponential backoff: 1,2,4,8,16,16...
    delaySec = 1
    for i = 1 to m.reconnectAttempts - 1
        delaySec = delaySec * 2
    end for
    if delaySec > 16 then delaySec = 16

    ? getLogTimestamp(); " [VideoPlayer] beginLiveReconnect reason="; reason; " attempt="; m.reconnectAttempts; "/"; m.maxReconnectAttempts
    showTemporaryMessage("Reconnecting... (" + m.reconnectAttempts.toStr() + "/" + m.maxReconnectAttempts.toStr() + ")")

    if m.watchdogTimer <> invalid
        m.watchdogTimer.control = "stop"
    end if

    m.reconnectTimer = CreateObject("roSGNode", "Timer")
    m.reconnectTimer.duration = delaySec
    m.reconnectTimer.repeat = false
    m.reconnectTimer.observeField("fire", "doLiveReconnect")
    m.reconnectTimer.control = "start"
end sub

sub cleanupReconnectTask()
    m.reconnectTask = destroyTask(m.reconnectTask, "response")
end sub

sub doLiveReconnect()
    if m.isExiting = true then return

    if m.reconnectTimer <> invalid
        m.reconnectTimer.control = "stop"
        m.reconnectTimer = invalid
    end if

    ' Clean up any prior reconnect task before creating a new one
    cleanupReconnectTask()

    ' A new Twitch link counts as a new viewer and replays the ads, which then
    ' freeze again. So first restart on the link we already have (live-edge
    ' PlayStart is re-applied by playContent). If that froze again within
    ' 2 minutes, or the link errored, fetch a new one below. Only the first
    ' attempt of a stall episode may do this: retries of a failed refresh or an
    ' auth error must go to the new-link path so the attempt cap stays bounded.
    nowSec = CreateObject("roDateTime").AsSeconds()
    if m.reconnectReason = "stall" and m.reconnectAttempts = 1 and nowSec - m.sameLinkRestartSec > 120
        m.sameLinkRestartSec = nowSec
        ? getLogTimestamp(); " [VideoPlayer] Restarting on the same stream link"
        m.allowBreak = false
        exitPlayer()
        m.allowBreak = true
        attempts = m.reconnectAttempts
        playContent(true)
        ' playContent resets the counter; keep it until the restart really recovers.
        m.reconnectAttempts = attempts
        m.sameLinkPending = true
        m.lastReconnectSuccessSec = nowSec ' cooldown, same as a new-link restart
        if m.watchdogTimer <> invalid then m.watchdogTimer.control = "start"
        return
    end if
    ? getLogTimestamp(); " [VideoPlayer] Same link froze again within 2 minutes, asking Twitch for a new link"

    ' Re-fetch playlist/auth via GetTwitchContent
    m.reconnectTask = CreateObject("roSGNode", "GetTwitchContent")
    m.reconnectTask.observeField("response", "onLiveReconnectResponse")
    m.reconnectTask.contentRequested = m.top.contentRequested.getFields()
    m.reconnectTask.functionName = "main"
    m.reconnectTask.control = "run"
end sub

sub onLiveReconnectResponse()
    if m.isExiting = true
        cleanupReconnectTask()
        return
    end if

    if m.reconnectTask = invalid or m.reconnectTask.response = invalid
        cleanupReconnectTask()
        checkStillLive(false)
        beginLiveReconnect("refresh_failed")
        return
    end if

    if m.reconnectTask.response.contentType = "ERROR"
        cleanupReconnectTask()
        beginLiveReconnect("refresh_failed")
        return
    end if

    ' Capture response before cleanup
    refreshedContent = m.reconnectTask.response
    refreshedMetadata = m.reconnectTask.metadata
    cleanupReconnectTask()

    ' Apply fresh content + metadata
    m.top.content = refreshedContent
    m.top.metadata = refreshedMetadata

    ' Reset stall tracking
    m.lastGoodPosition = invalid
    m.stallSeconds = 0
    m.sameLinkRestartSec = 0 ' fresh link: the next freeze gets a same-link restart again
    m.sameLinkPending = false

    ' Restart playback in-place without exiting the scene. isRecovery=true
    ' so the new StitchVideo skips its startup live-edge seek — re-anchoring
    ' immediately after a stall would shrink buffer headroom and risk
    ' feeding the next stall. User can re-open the stream from the home or
    ' channel page if they want the low-latency seek again.
    m.allowBreak = false
    exitPlayer()
    m.allowBreak = true
    playContent(true)

    ' Mark successful reconnect (cooldown prevents immediate re-triggers)
    m.lastReconnectSuccessSec = CreateObject("roDateTime").AsSeconds()

    ' Success -> reset attempt counter and restart watchdog
    m.reconnectAttempts = 0
    if m.watchdogTimer <> invalid
        m.watchdogTimer.control = "start"
    end if
end sub

' A live stream routed through the built-in server (ad-freeze fix) restarts once on the direct Twitch
' links when that server looks dead (task stopped, loop silent for 15 s) or failed a live list since this
' playback began. The server is then left out for the rest of this session, including reconnects.
function fallbackToDirectLive(reason as string) as boolean
    content = m.top.content
    request = m.top.contentRequested
    if content = invalid or request = invalid or request.contentType <> "LIVE" or request.skipLiveRoute = true then return false
    if not isLiveRouted(content.url) then return false
    server = m.global.demuxServer
    if server <> invalid and server.state = "run" and server.ready = true
        if uptime(0) - server.beat < 15 and server.liveFailures = m.liveFailuresAtStart then return false
    end if
    ? getLogTimestamp(); " [VideoPlayer] Built-in server failed a live list ("; reason; "), restarting on the direct Twitch link"
    trackEvent("live_route_fallback", { reason: reason })
    request.skipLiveRoute = true
    content.url = directLiveUrl(content.url)
    if content.StreamUrls <> invalid
        urls = []
        for each streamUrl in content.StreamUrls
            urls.push(directLiveUrl(streamUrl))
        end for
        content.StreamUrls = urls
    end if
    content.ForwardQueryStringParams = true
    metadata = []
    entries = m.top.metadata
    if entries = invalid then entries = []
    for each entry in entries
        direct = {}
        direct.Append(entry)
        if direct.StreamUrls <> invalid
            urls = []
            for each streamUrl in direct.StreamUrls
                urls.push(directLiveUrl(streamUrl))
            end for
            direct.StreamUrls = urls
        end if
        if direct.Streams <> invalid
            streams = []
            for each stream in direct.Streams
                copy = {}
                copy.Append(stream)
                copy.url = directLiveUrl(stream.url)
                streams.push(copy)
            end for
            direct.Streams = streams
        end if
        direct.ForwardQueryStringParams = true
        metadata.push(direct)
    end for
    m.top.metadata = metadata
    m.allowBreak = false
    exitPlayer()
    m.allowBreak = true
    playContent(true)
    return true
end function

sub retryPlayback()
    ? getLogTimestamp(); " [VideoPlayer] retryPlayback() — restarting playback"
    m.retryTimer = invalid
    if fallbackToDirectLive("retry") then return
    ' isRecovery=true: same reasoning as onLiveReconnectResponse — we just
    ' hit a stream error, conditions are degraded, prioritize stability
    ' over latency. The user can re-open the stream to get the seek again.
    m.allowBreak = false
    exitPlayer()
    m.allowBreak = true
    playContent(true)
end sub

sub refreshAuthAndRetry()
    ' TODO: Implement auth refresh logic
    ' For now, just retry
    if m.top.contentRequested <> invalid and m.top.contentRequested.contentType = "LIVE"
        ' The token on this link is no longer accepted: restarting on it cannot work.
        m.sameLinkRestartSec = CreateObject("roDateTime").AsSeconds()
        beginLiveReconnect("auth")
        return
    end if
    retryPlayback()
end sub

function findLowerQuality() as dynamic
    if m.video.qualityOptions = invalid or m.video.qualityOptions.count() = 0
        return invalid
    end if

    currentQuality = m.video.selectedQuality
    if currentQuality = invalid
        currentQuality = m.video.qualityOptions[0]
    end if

    ' Find current index
    currentIndex = -1
    for i = 0 to m.video.qualityOptions.count() - 1
        if m.video.qualityOptions[i] = currentQuality
            currentIndex = i
            exit for
        end if
    end for

    ' Return next lower quality
    if currentIndex >= 0 and currentIndex < m.video.qualityOptions.count() - 1
        return m.video.qualityOptions[currentIndex + 1]
    end if

    return invalid
end function

sub showErrorDialog(title as string, message as string)
    dialog = CreateObject("roSGNode", "Dialog")
    dialog.title = title
    dialog.message = message
    dialog.buttons = ["OK"]
    dialog.observeField("buttonSelected", "onErrorDialogDismissed")
    ' Use the scene's dialog property, not m.top.dialog
    scene = m.top.getScene()
    if scene <> invalid
        scene.dialog = dialog
    end if
    m.errorDialog = dialog
end sub

sub onErrorDialogDismissed()
    ' The player may already have left the scene (getScene() is then invalid), so close the dialog itself.
    if m.errorDialog <> invalid
        m.errorDialog.unobserveField("buttonSelected")
        m.errorDialog.close = true
    end if
    scene = m.top.getScene()
    if scene <> invalid
        scene.dialog = invalid
    end if
    m.errorDialog = invalid
    ' Paths that already exited must not send a second Back.
    if m.isExiting <> true then exitPlayer()
end sub

sub showTransmuxWarning()
    m.transmuxButtonIndex = -1
    dialog = createObject("roSGNode", "StandardMessageDialog")
    dialog.title = "Enhanced Broadcasting Stream"
    remote = m.global.remoteConfig
    m.transmuxCanEnable = not (type(remote) = "roAssociativeArray" and remote.builtinSplitter = false)
    if m.transmuxCanEnable
        dialog.message = ["This stream uses Twitch Enhanced Broadcasting, a video format Roku's player can't play on its own.", "", "Stitch can start a built-in proxy so it plays normally. It uses a bit more memory and CPU while you watch.", "", "You can turn it off anytime in Settings > Built-in Enhanced Broadcasting Splitter."]
        dialog.buttons = ["Turn On and Play", "Go Back", "Try Anyway"]
    else
        dialog.message = ["This stream uses Twitch Enhanced Broadcasting, a video format Roku's player can't play on its own.", "", "The built-in proxy is temporarily unavailable, so this stream may not play."]
        dialog.buttons = ["Go Back", "Try Anyway"]
    end if
    dialog.observeField("buttonSelected", "onTransmuxDialogButton")
    dialog.observeField("wasClosed", "onTransmuxDialogClosed")
    scene = m.top.getScene()
    if scene <> invalid
        scene.dialog = dialog
    end if
end sub

sub onTransmuxDialogButton()
    scene = m.top.getScene()
    if scene <> invalid and scene.dialog <> invalid
        m.transmuxButtonIndex = scene.dialog.buttonSelected
        scene.dialog.close = true
    end if
end sub

sub onTransmuxDialogClosed()
    scene = m.top.getScene()
    if scene <> invalid
        scene.dialog = invalid
    end if
    ' Without the "Turn On and Play" button the indexes shift down by one.
    index = m.transmuxButtonIndex
    if index >= 0 and m.transmuxCanEnable = false then index++
    if index = 0
        enableSplitterAndReload()
    else if index = 2
        playContent()
    else
        exitPlayer()
    end if
end sub

sub enableSplitterAndReload()
    set_user_setting("proxy.builtin", "true")
    startBuiltinSplitter()
    m.splitter = m.global.demuxServer
    if m.splitter = invalid or not isBuiltinSplitterEnabled()
        m.splitter = invalid
        showErrorDialog("Enhanced Broadcasting", "The built-in proxy is temporarily unavailable.")
        return
    end if
    m.splitter.observeField("ready", "onSplitterChanged")
    m.splitter.observeField("state", "onSplitterChanged")
    onSplitterChanged()
end sub

' Reloads the stream once the splitter is listening, or reports that it failed to start.
sub onSplitterChanged()
    if m.splitter = invalid then return
    ready = m.splitter.ready = true
    if not ready and m.splitter.state <> "stop" then return
    m.splitter.unobserveField("ready")
    m.splitter.unobserveField("state")
    m.splitter = invalid
    if not ready
        showErrorDialog("Enhanced Broadcasting", "The built-in proxy couldn't start. Restart Stitch and try again.")
        return
    end if
    contentRequested = m.PlayVideo.contentRequested
    m.PlayVideo = destroyTask(m.PlayVideo, "response")
    m.PlayVideo = CreateObject("roSGNode", "GetTwitchContent")
    m.PlayVideo.observeField("response", "OnResponse")
    m.PlayVideo.contentRequested = contentRequested
    m.PlayVideo.functionName = "main"
    m.PlayVideo.control = "run"
end sub

sub onDurationChanged()
    ' This is observed on m.video.
    ' StitchVideo/CustomVideo have their own onDurationChange for UI.
    ' ? "[VideoPlayer] Global onDurationChanged: "; m.video.duration
end sub

sub onVideoBack()
    ' Called when CustomVideo's back field is true
    m.allowBreak = true
    exitPlayer()
end sub

sub showTemporaryMessage(message as string)
    ' For now, we'll skip temporary messages since we can't call external functions on Video nodes
    ' The error handling still works with the showErrorDialog function
    ? getLogTimestamp(); " [VideoPlayer] Status: "; message
end sub

sub dismissTemporaryMessage()
    ' No-op for now
end sub

' Safety net: VideoPlayer can be removed from the scene without exitPlayer() having run
' (e.g. the Back button path sets backPressed on the parent). Never leave the player running.
sub onDestroy()
    m.allowBreak = false
    exitPlayer()
    m.isExiting = true
    m.PlayVideo = destroyTask(m.PlayVideo, "response")
    ' Final teardown only (exitPlayer also serves the reconnect path, which keeps these)
    if m.watchdogTimer <> invalid
        m.watchdogTimer.control = "stop"
        m.watchdogTimer.unobserveField("fire")
    end if
    if m.bufferCheckTimer <> invalid
        m.bufferCheckTimer.control = "stop"
        m.bufferCheckTimer.unobserveField("fire")
        m.bufferCheckTimer = invalid
    end if
    if m.chatWindow <> invalid then m.chatWindow.unobserveField("visible")
end sub
