' Chat replay for VODs.
'
' Twitch stores every chat message of a VOD with the offset in seconds at which
' it was sent. This task pages through them and hands them to the Chat renderer
' in the same shape ChatJob produces from IRC, paced against the playback
' position, so the viewer sees chat as it was during the live broadcast.
'
' Chat pushes m.top.position; a jump in that value (a seek, or the first
' position after a resume) drops the buffer and re-anchors the query.

sub init()
    m.top.functionName = "vodChatMain"
    ' Fetch ahead while fewer than this many buffered comments are still unshown
    m.bufferLowWatermark = 25
end sub

sub vodChatMain()
    if m.top.videoId = "" then return

    ' Teardown signal: read from a port without a rendezvous, unlike an m.top read
    m.port = createObject("roMessagePort")
    m.top.observeField("stopRequested", m.port)

    buffer = []
    cursor = invalid
    hasNextPage = true
    lastPosition = invalid

    ' A stop sent before the observer existed never reaches the port
    while not m.top.stopRequested and m.port.getMessage() = invalid
        position = m.top.position
        if position < 0
            ' Playback has not reported a position yet
            sleep(200)
            continue while
        end if

        if isSeek(lastPosition, position)
            buffer = []
            cursor = invalid
            hasNextPage = true
            ' Drop what the renderer still shows from the position we left
            m.top.resync = m.top.resync + 1
        end if
        lastPosition = position

        if hasNextPage and buffer.count() < m.bufferLowWatermark
            ' Without a cursor this anchors at the position instead, which is
            ' also how a failed request recovers: it retries from where we are.
            page = fetchComments(m.top.videoId, position, cursor)
            if page = invalid
                sleep(1000) ' transient failure, try again on the next pass
            else
                buffer.append(page.comments)
                cursor = page.cursor
                hasNextPage = page.hasNextPage
            end if
            ' The position was sampled before the request: re-read it rather
            ' than emit against a position a seek may have invalidated.
            continue while
        end if

        if buffer.count() > 0 and buffer[0].offset <= position
            if m.top.readyForNextComment
                m.top.nextCommentObj = buffer.shift()
            else
                sleep(50)
            end if
        else
            ' Idle: every pass costs a render-thread rendezvous per m.top read
            sleep(250)
        end if
    end while

    m.top.unobserveField("stopRequested")
    m.top.control = "STOP"
end sub

' True when playback moved somewhere the buffered comments no longer cover:
' any rewind, or a forward jump larger than the loop could have played through.
' The forward bound stays under the player's 10 s fast-forward step, so one
' press re-anchors instead of dumping the skipped comments in a burst.
function isSeek(lastPosition as dynamic, position as float) as boolean
    if lastPosition = invalid then return true
    return position < lastPosition - 2 or position > lastPosition + 5
end function

' One page of comments. Pass contentOffsetSeconds to anchor at a position, or a
' cursor to continue from the previous page. Returns invalid on any failure.
function fetchComments(videoId as string, contentOffsetSeconds as dynamic, cursor as dynamic) as dynamic
    variables = { "videoID": videoId }
    if cursor <> invalid
        variables["cursor"] = cursor
    else
        variables["contentOffsetSeconds"] = Int(contentOffsetSeconds)
    end if

    deviceCode = get_user_setting("device_code")
    if deviceCode = invalid then return invalid

    req = HttpRequest({
        url: "https://gql.twitch.tv/gql",
        method: "POST",
        timeout: 10000,
        headers: {
            "Accept": "*/*",
            "Client-Id": "ue6666qo983tsx6so1t0vnawi233wa",
            "Device-ID": deviceCode,
            "Origin": "https://android.tv.twitch.tv",
            "Referer": "https://android.tv.twitch.tv/"
        },
        data: {
            query: ReadAsciiFile("pkg:/source/graphql/VideoComments_Query.gql"),
            variables: variables
        }
    })
    event = req.send()
    if event = invalid then return invalid
    body = event.getString()
    if body = invalid then return invalid
    rsp = ParseJSON(body)
    comments = rsp?.data?.video?.comments
    if comments = invalid or comments.edges = invalid then return invalid

    page = { comments: [], cursor: cursor, hasNextPage: comments.pageInfo?.hasNextPage = true }
    for each edge in comments.edges
        comment = buildComment(edge.node)
        if comment <> invalid then page.comments.push(comment)
        if edge.cursor <> invalid then page.cursor = edge.cursor
    end for
    ' No cursor to continue from means no further page, whatever pageInfo says
    if page.cursor = invalid then page.hasNextPage = false
    return page
end function

' Converts one comment into the assoc array Chat.onNewCommentObj expects from
' ChatJob, so the renderer needs no VOD-specific branch. `offset` is the extra
' field this task adds, used only for pacing.
function buildComment(node as dynamic) as dynamic
    if node = invalid or node.message = invalid then return invalid
    displayName = node.commenter?.displayName
    if displayName = invalid or displayName = "" then return invalid

    fragments = node.message.fragments
    if fragments = invalid then fragments = []
    message = ""
    emotes = {}
    for each fragment in fragments
        text = fragment.text
        if text = invalid then text = ""
        ' The renderer trims the message before reading emote positions, so no
        ' leading whitespace may be counted into them.
        if message = ""
            while text.left(1) = " "
                text = text.mid(1)
            end while
        end if
        emoteId = fragment.emote?.emoteID
        if emoteId <> invalid and text <> ""
            ' Same shape parseTags() produces for the IRC "emotes" tag, so the
            ' renderer reads VOD and live emotes through one code path.
            instance = { startPosition: Str(message.len()).trim(), endPosition: Str(message.len() + text.len() - 1).trim() }
            if emotes[emoteId] = invalid
                emotes[emoteId] = [instance]
            else
                emotes[emoteId].push(instance)
            end if
        end if
        message += text
    end for
    if message.trim() = "" then return invalid

    badges = []
    userBadges = node.message.userBadges
    if userBadges = invalid then userBadges = []
    for each badge in userBadges
        if badge.setID <> invalid and badge.setID <> "" then badges.push(badge.setID + "/" + badge.version)
    end for

    color = node.message.userColor
    if color = invalid then color = ""

    offset = node.contentOffsetSeconds
    if offset = invalid then offset = 0

    return {
        tags: {
            display_name: displayName,
            color: color,
            badges: badges,
            emotes: emotes
        },
        parameters: message,
        offset: offset
    }
end function
