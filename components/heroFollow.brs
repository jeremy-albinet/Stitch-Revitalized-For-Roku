' Follow / Unfollow for the logged-in account.
' Entry points: * on a tile or ChannelPage (followTargetFromPage), "Follow or unfollow" in the
' sidebar menu (followRequested). Both end up in startFollowFlow: look up the state, ask, act, confirm.

function isFollowAvailable() as boolean
    return get_setting("active_user", "$default$") <> "$default$" and get_user_setting("access_token") <> invalid
end function

' { login, name } for the channel under the cursor on the active page, or invalid.
function followTargetFromPage() as object
    if m.activeNode = invalid then return invalid
    kind = m.activeNode.subtype()
    content = invalid
    if kind = "ChannelPage"
        content = m.activeNode.contentRequested
    else if kind = "Following" or kind = "Browse" or kind = "Search" or kind = "GamePage"
        rowlist = m.activeNode.findNode("homeRowList")
        if rowlist = invalid then rowlist = m.activeNode.findNode("browseRowList")
        if rowlist = invalid or not rowlist.isInFocusChain() or rowlist.content = invalid then return invalid
        cell = rowlist.rowItemFocused
        row = rowlist.content.getChild(cell[0])
        if row <> invalid then content = row.getChild(cell[1])
    end if
    if content = invalid or content.streamerLogin = "" then return invalid
    name = content.streamerDisplayName
    if name = "" then name = content.streamerLogin
    target = { login: content.streamerLogin, name: name }
    ' A VOD tile on Home is a Continue Watching entry
    if kind = "Following" and content.contentType = "VOD" and content.contentId <> "" then target.vodId = content.contentId
    return target
end function

' * on a Continue Watching tile: Remove, plus Follow or Unfollow when logged in.
sub startContinueMenu(target as object)
    if m.followTask <> invalid or m.followDialog <> invalid then return
    m.followTarget = target
    m.followTarget.user = get_setting("active_user")
    canFollow = isFollowAvailable() and LCase(target.login) <> LCase(get_user_setting("login", ""))
    if canFollow
        m.followTask = createApiTask("getFollowState", "onContinueFollowState", { params: { login: target.login } })
    else
        showContinueDialog(invalid)
    end if
end sub

sub onContinueFollowState()
    rsp = m.followTask.response
    m.followTask = destroyTask(m.followTask, "response")
    ' No follow button when the lookup failed; Remove still works
    showContinueDialog(rsp)
end sub

sub showContinueDialog(followState as dynamic)
    buttons = [tr("Remove from Continue Watching")]
    actions = ["remove"]
    if followState <> invalid
        m.followTarget.id = followState.id
        m.followTarget.following = followState.following
        label = tr("Follow")
        if followState.following then label = tr("Unfollow")
        buttons.push(label + " " + m.followTarget.name)
        actions.push("follow")
    end if
    buttons.push(tr("Cancel"))
    actions.push("cancel")
    showFollowDialog(m.followTarget.name, "", buttons)
    m.continueActions = actions
end sub

sub onContinueAction(action as string)
    if action = "follow"
        runFollowAction()
    else if action = "remove"
        if isFollowAvailable()
            m.followTask = createApiTask("deleteUserViewedVideo", "onContinueRemoved", { params: { id: m.followTarget.vodId } })
        else
            finishContinueRemove()
        end if
    end if
end sub

sub onContinueRemoved()
    rsp = m.followTask.response
    m.followTask = destroyTask(m.followTask, "response")
    deleted = rsp?.data?.deleteUserViewedVideo
    if deleted = invalid or deleted.error <> invalid or rsp.errors <> invalid
        ? "[ContinueWatching] remove failed: "; FormatJson(rsp)
        if not isFollowProfileCurrent() then return
        showFollowDialog(m.followTarget.name, tr("Could not remove the video. Try again later."), [tr("OK")])
        return
    end if
    finishContinueRemove()
end sub

' The profile that started the request still being the active one.
function isFollowProfileCurrent() as boolean
    return m.followTarget.user = get_setting("active_user")
end function

sub finishContinueRemove()
    ' Write to the profile that started the removal, even if the user switched meanwhile
    removeLocalBookmark(m.followTarget.vodId, m.followTarget.user)
    if not isFollowProfileCurrent() then return
    if m.activeNode <> invalid and m.activeNode.subtype() = "Following" then m.activeNode.removedVideoId = m.followTarget.vodId
end sub

sub onFollowRequested()
    request = m.recentBar.followRequested
    if request <> invalid then startFollowFlow(request.login, request.name)
end sub

sub startFollowFlow(login as string, name as string)
    if not isFollowAvailable() or m.followTask <> invalid or m.followDialog <> invalid then return
    ' Following yourself is rejected by Twitch; skip it quietly.
    if LCase(login) = LCase(get_user_setting("login", "")) then return
    m.followTarget = { login: login, name: name, user: get_setting("active_user") }
    m.followTask = createApiTask("getFollowState", "onFollowState", { params: { login: login } })
end sub

sub onFollowState()
    rsp = m.followTask.response
    m.followTask = destroyTask(m.followTask, "response")
    if rsp = invalid
        showFollowDialog(m.followTarget.name, tr("Could not load follow status. Try again later."), [tr("OK")])
        return
    end if
    m.followTarget.id = rsp.id
    m.followTarget.following = rsp.following
    label = tr("Follow")
    if rsp.following then label = tr("Unfollow")
    showFollowDialog(m.followTarget.name, "", [label, tr("Cancel")])
end sub

' Buttons: [action, Cancel] for the question, [OK] for a notice.
sub showFollowDialog(title as string, message as string, buttons as object)
    closeFollowDialog()
    dialog = CreateObject("roSGNode", "StandardMessageDialog")
    dialog.title = title
    if message <> "" then dialog.message = [message]
    dialog.buttons = buttons
    dialog.observeField("buttonSelected", "onFollowDialogButton")
    dialog.observeField("wasClosed", "onFollowDialogClosed")
    m.followDialogIsQuestion = (buttons.Count() = 2)
    m.continueActions = invalid
    m.followDialog = dialog
    m.top.dialog = dialog
end sub

sub closeFollowDialog()
    m.continueActions = invalid
    if m.followDialog = invalid then return
    m.followDialog.unobserveField("buttonSelected")
    m.followDialog.unobserveField("wasClosed")
    m.followDialog.close = true
    m.followDialog = invalid
end sub

sub onFollowDialogButton()
    if m.followDialog = invalid then return
    pressed = m.followDialog.buttonSelected
    isQuestion = m.followDialogIsQuestion
    closed = m.followDialog
    actions = m.continueActions
    closeFollowDialog()
    restoreFollowFocus(closed)
    if actions <> invalid
        if pressed >= 0 and pressed < actions.Count() then onContinueAction(actions[pressed])
        return
    end if
    if not isQuestion or pressed <> 0 then return
    runFollowAction()
end sub

sub runFollowAction()
    functionName = "followChannel"
    if m.followTarget.following then functionName = "unfollowChannel"
    m.followTask = createApiTask(functionName, "onFollowResult", { params: { id: m.followTarget.id } })
end sub

' Back dismissed the dialog.
sub onFollowDialogClosed()
    if m.followDialog = invalid then return
    closed = m.followDialog
    m.followDialog.unobserveField("buttonSelected")
    m.followDialog.unobserveField("wasClosed")
    m.followDialog = invalid
    restoreFollowFocus(closed)
end sub

sub restoreFollowFocus(closed as object)
    restoreFocusAfterDialog(closed)
    if m.recentBar.itemHasFocus then m.recentBar.setFocus(true)
end sub

sub onFollowResult()
    rsp = m.followTask.response
    m.followTask = destroyTask(m.followTask, "response")
    result = rsp?.data?.followUser
    if m.followTarget.following then result = rsp?.data?.unfollowUser
    name = m.followTarget.name
    if not isFollowProfileCurrent() then return
    if result = invalid or rsp.errors <> invalid
        ? "[Follow] failed: "; FormatJson(rsp)
        showFollowDialog(name, tr("Could not update follow. Nothing changed."), [tr("OK")])
        return
    end if
    if m.followTarget.following
        showFollowDialog(name, tr("Unfollowed"), [tr("OK")])
    else
        showFollowDialog(name, tr("Now following"), [tr("OK")])
    end if
    ' Home lists the result: reload it, also when it sits in the back stack under a ChannelPage
    for each node in m.footprints
        if node.subtype() = "Following" then node.refreshNow = true
    end for
    if m.activeNode <> invalid and m.activeNode.subtype() = "Following" then m.activeNode.refreshNow = true
end sub

sub destroyFollow()
    m.followTask = destroyTask(m.followTask, "response")
    closeFollowDialog()
    if m.recentBar <> invalid then m.recentBar.unobserveField("followRequested")
end sub
