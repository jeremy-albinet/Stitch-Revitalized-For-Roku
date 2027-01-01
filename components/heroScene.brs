sub init()
    analyticsTask = CreateObject("roSGNode", "AnalyticsTask")
    analyticsTask.control = "RUN"
    m.global.addFields({ analyticsTask: analyticsTask })

    ' Built-in server: always on for the live-list ad fix; splits Enhanced streams only when the splitter
    ' is enabled. A remote "off" that arrives later is honoured when each stream is routed.
    startBuiltinSplitter()
    ' Remote kill switch: fetched in the background, the app never waits on it.
    m.global.addFields({ remoteConfig: {} })
    m.remoteConfigTask = CreateObject("roSGNode", "RemoteConfig")
    m.remoteConfigTask.observeField("result", "onRemoteConfig")
    m.remoteConfigTask.control = "run"

    validateActiveUser(false)
    VersionJobs()
    m.top.backgroundUri = ""
    m.top.backgroundColor = m.global.constants.colors.hinted.grey1
    m.activeNode = invalid
    m.recentBar = m.top.findNode("recentlyWatchedBar")
    m.recentBar.observeField("contentSelected", "onRecentSelected")
    m.recentBar.observeField("becameEmpty", "onRecentEmpty")
    m.recentBar.observeField("followRequested", "onFollowRequested")
    m.menu = m.top.findNode("MenuBar")
    m.menu.showSearchIcon = false
    menuOptions = ["Home", "Browse", "Search"]
    if m.global.appInfo.IsDev then menuOptions.push("Anonymous")
    m.menu.menuOptionsText = menuOptions
    m.menu.observeField("buttonSelected", "onMenuSelection")
    m.menu.setFocus(true)
    if get_setting("active_user") = invalid
        set_setting("active_user", "$default$")
    end if
    m.footprints = []
    ' Migrate an existing logged-in user into the profile index
    if get_setting("active_user", "$default$") <> "$default$" and get_user_setting("access_token") <> invalid
        saveProfile(get_setting("active_user"))
    end if
    if getProfiles().Count() >= 2
        showProfilePicker(true)
    else if get_user_setting("device_code") = invalid
        m.getDeviceCodeTask = createApiTask("getRendezvouzToken", "handleDeviceCode")
    else
        onMenuSelection()
    end if

    sendAppOpenedEvents()
end sub

sub onRemoteConfig()
    result = m.remoteConfigTask.result
    m.remoteConfigTask = destroyTask(m.remoteConfigTask, "result")
    if result <> invalid and result.ok = true
        m.global.remoteConfig = result.config
    end if

    ' No-op if it already started at launch; starts it if the remote config arrived first.
    startBuiltinSplitter()

    showRemoteMessage()
end sub

' Small dismissible notice. Only shown when the home screen is up and no other dialog is
' showing; otherwise it is retried after the home screen loads, or at the next launch.
' It is marked seen only once the user dismisses it.
sub showRemoteMessage()
    message = remoteFlag("message", "")
    if message = "" or message = get_setting("remote.last_message", "") then return
    if m.remoteMessageDialog <> invalid or m.activeNode = invalid then return
    scene = m.top.getScene()
    if scene = invalid or scene.dialog <> invalid then return
    dialog = createObject("roSGNode", "StandardMessageDialog")
    dialog.title = "Notice"
    dialog.message = [message]
    dialog.buttons = ["OK"]
    dialog.observeField("buttonSelected", "onRemoteMessageButton")
    dialog.observeField("wasClosed", "onRemoteMessageClosed")
    scene.dialog = dialog
    m.remoteMessageDialog = dialog
    m.remoteMessageText = message
end sub

sub onRemoteMessageButton()
    set_setting("remote.last_message", m.remoteMessageText)
    if m.remoteMessageDialog <> invalid then m.remoteMessageDialog.close = true
end sub

' Back from the user marks it seen; being replaced by another dialog does not.
sub onRemoteMessageClosed()
    if m.remoteMessageDialog = invalid then return
    scene = m.top.getScene()
    ' Seen unless another dialog took its place: on Back, scene.dialog is still this notice (or empty).
    replaced = scene <> invalid and scene.dialog <> invalid and not scene.dialog.isSameNode(m.remoteMessageDialog)
    if not replaced then set_setting("remote.last_message", m.remoteMessageText)
    closed = m.remoteMessageDialog
    m.remoteMessageDialog.unobserveField("buttonSelected")
    m.remoteMessageDialog.unobserveField("wasClosed")
    m.remoteMessageDialog = invalid
    if not replaced then restoreFocusAfterDialog(closed)
end sub

sub sendAppOpenedEvents()
    deviceInfo = CreateObject("roDeviceInfo")
    osVersion = deviceInfo.GetOSVersion()
    deviceModel = deviceInfo.GetModel()
    priorCrashReason = m.global.priorExitReason ' set by main.brs before scene creation

    rokuOsVersion = osVersion.major.toStr() + "." + osVersion.minor.toStr() + "." + osVersion.revision.toStr()

    appOpenProps = {
        device_model: deviceModel,
        roku_os_version: rokuOsVersion,
        ui_locale: deviceInfo.GetCurrentLocale(),
        ui_resolution: deviceInfo.GetUIResolution().name,
        connection_type: deviceInfo.GetConnectionType(),
        eb_mode: getEnhancedBroadcastingMode()
    }
    availableMemoryKb = getAvailableMemoryKb()
    if availableMemoryKb <> invalid then appOpenProps.available_memory_mb = availableMemoryKb \ 1024
    if priorCrashReason <> invalid and priorCrashReason <> ""
        appOpenProps.prior_exit_reason = priorCrashReason
    end if

    ' Once per device per day (enough for daily actives and device/OS mix),
    ' plus every launch that follows a crash so crash counts stay complete.
    ' AnalyticsTask writes the marker after PostHog accepts the event.
    today = CreateObject("roDateTime").ToISOString().Left(10)
    if appOpenProps.prior_exit_reason <> invalid or get_setting("analytics.last_app_opened") <> today
        trackEvent("app_opened", appOpenProps)
    end if

    isLoggedIn = get_setting("active_user", "$default$") <> "$default$" and get_user_setting("access_token") <> invalid
    analyticsIdentify({
        app_version: m.global.appInfo.Version.Version,
        device_model: deviceModel,
        roku_os_version: rokuOsVersion,
        is_dev: m.global.appInfo.IsDev,
        is_logged_in: isLoggedIn
    })
end sub

' Mirrors the playback choice in GetTwitchContent: a proxy URL wins over the built-in splitter.
function getEnhancedBroadcastingMode() as string
    if get_user_setting("proxy.url", "").trim() <> "" then return "proxy"
    if isBuiltinSplitterEnabled() then return "builtin"
    return "off"
end function

' Kilobytes available to the channel, or invalid when the firmware lacks roAppMemoryMonitor.
function getAvailableMemoryKb() as dynamic
    try
        monitor = CreateObject("roAppMemoryMonitor")
        if monitor <> invalid then return monitor.GetChannelAvailableMemory()
    catch e
    end try
    return invalid
end function

sub cleanUserData()
    active_user = get_setting("active_user", "$default$")
    if active_user <> "$default$"
        unset_user_setting("access_token")
        unset_user_setting("device_code")
        ? "default Registry keys: "; getRegistryKeys("$default$")
        removeProfile(active_user)
        NukeRegistry(active_user)
        set_setting("active_user", "$default$")
        ? "active User: "; get_setting("active_user", "$default$")
        ensureAnonDeviceCode()
    else
        for each key in getRegistryKeys("$default$")
            ' Bookmarks are per device, not per account: keep them so anonymous replays resume.
            if key <> "temp_device_code" and key <> "device_code" and key <> "VideoBookmarks" and key <> "VideoBookmarkTimes"
                unset_user_setting(key)
            end if
        end for
    end if
end sub

' Validates the active account's token. A result for an account that is no longer active is dropped,
' so a slow check for one profile can never clean up another.
' fromPicker: an expired profile picked by the user sends them back to the picker instead of an empty home.
sub validateActiveUser(fromPicker as boolean)
    ' Anonymous has no token; a 401 here would run cleanUserData() and wipe every saved setting.
    if not needsTokenValidation(get_setting("active_user", "$default$")) then return
    m.validateOauthToken = destroyTask(m.validateOauthToken, "response")
    m.validatingFromPicker = fromPicker
    m.validatingUser = get_setting("active_user", "$default$")
    m.validateOauthToken = createApiTask("validateOauthToken", "ValidateUserLogin")
end sub

sub ValidateUserLogin()
    if m.validatingUser <> get_setting("active_user", "$default$") then return
    if m.validateOauthToken?.response?.tokenValid <> invalid
        tokenValid = m.validateOauthToken.response.tokenValid
    else
        tokenValid = false
    end if
    if tokenValid
        ? "User Token Seems Valid"
    else
        cleanUserData()
        m.menu.updateUserIcon = true
        if m.validatingFromPicker
            onLogoutFinished()
        else
            refreshProfilePicker()
        end if
    end if
end sub

function focusedMenuItem()
    focusedItem = ""
    if m.menu?.focusedChild?.focusedChild?.id <> invalid
        focusedItem = m.menu.focusedChild.focusedChild.id.toStr()
    end if
    return focusedItem
end function

sub VersionJobs()
    if m.global.appinfo.version.major.toInt() = 2 and m.global.appinfo.version.minor.toInt() = 3
        ' Clean Up Job for switching default profile name to "$default$" as "default" is technically a possible twitch user.
        if get_setting("active_user") <> invalid and get_setting("active_user") = "default"
            set_setting("active_user", "$default$")
        end if
    end if

    lastSeenVersion = get_setting("last_seen_version")

    changelog = getChangelog()
    sortedVersions = getSortedChangelogVersions(changelog)

    ' Collect changelog entries newer than lastSeenVersion.
    ' When lastSeenVersion is invalid (first install), all entries are shown.
    pendingLines = []
    for each v in sortedVersions
        isNew = (lastSeenVersion = invalid) or (compareVersions(v, lastSeenVersion) > 0)
        if isNew and changelog[v] <> invalid
            if pendingLines.count() > 0
                pendingLines.push("")
            end if
            pendingLines.push("v" + v)
            for each line in changelog[v]
                pendingLines.push("  - " + line)
            end for
        end if
    end for

    if pendingLines.count() > 0
        m.pendingChangelog = pendingLines
    end if
end sub

sub showChangelogDialog()
    if m.pendingChangelog = invalid or m.pendingChangelog.count() = 0 then return

    lines = m.pendingChangelog
    lines.push("")
    lines.push("Found a bug or have a suggestion? Visit bit.ly/roku-twitch")

    dialog = createObject("roSGNode", "StandardMessageDialog")
    dialog.title = "What's New"
    dialog.message = lines
    dialog.width = 1100
    dialog.buttons = ["Got it"]
    dialog.observeField("buttonSelected", "onChangelogDialogButtonSelected")
    dialog.observeField("wasClosed", "onChangelogDialogClosed")

    scene = m.top.getScene()
    if scene <> invalid
        scene.dialog = dialog
        m.changelogDialog = dialog
    end if
    m.pendingChangelog = invalid
end sub

' Fired when the user clicks "Got it" — persist version and close.
sub onChangelogDialogButtonSelected()
    set_setting("last_seen_version", m.global.appInfo.Version.Version)
    if m.changelogDialog <> invalid then m.changelogDialog.close = true
end sub

' Fired when the dialog is dismissed via Back without clicking "Got it".
' Persists last_seen_version so the dialog is not reshown for this version.
sub onChangelogDialogClosed()
    set_setting("last_seen_version", m.global.appInfo.Version.Version)
    closed = m.changelogDialog
    if m.changelogDialog <> invalid
        m.changelogDialog.unobserveField("buttonSelected")
        m.changelogDialog.unobserveField("wasClosed")
        m.changelogDialog = invalid
    end if
    restoreFocusAfterDialog(closed)
end sub

' Roku leaves focus on the scene when a dialog closes; hand it back to the page (or menu).
sub restoreFocusAfterDialog(closed as object)
    ' wasClosed can fire while scene.dialog still points at the closing dialog; clear it first so
    ' the pages' "dialog open" focus guard does not block the restore.
    scene = m.top.getScene()
    if scene <> invalid and scene.dialog <> invalid and closed <> invalid and scene.dialog.isSameNode(closed) then scene.dialog = invalid
    if m.activeNode <> invalid
        m.activeNode.setFocus(true)
    else
        m.menu.setFocus(true)
    end if
end sub

' Login moves device_code out of $default$, so after a logout anonymous GQL requests have none
' and every screen stays blank until a relaunch. Fetch a new one; only store it, the user is in Settings.
sub ensureAnonDeviceCode()
    if get_user_setting("device_code") <> invalid then return
    m.anonDeviceCodeTask = destroyTask(m.anonDeviceCodeTask, "response")
    m.anonDeviceCodeTask = createApiTask("getRendezvouzToken", "onAnonDeviceCode")
end sub

sub onAnonDeviceCode()
    response = m.anonDeviceCodeTask.response
    m.anonDeviceCodeTask = destroyTask(m.anonDeviceCodeTask, "response")
    if response?.device_code <> invalid and get_setting("active_user", "$default$") = "$default$"
        set_user_setting("device_code", response.device_code)
    end if
end sub

sub handleDeviceCode()
    if m.getDeviceCodeTask <> invalid
        response = m.getDeviceCodeTask.response
        if response = invalid then return
        set_user_setting("device_code", response.device_code)
    end if
    onMenuSelection()
end sub

function buildNode(name)
    if name = invalid then return invalid

    ' Dispatch to scene-specific factory
    if name = "Home"
        newNode = build_Following()
    else if name = "Anonymous"
        newNode = build_Anonymous()
    else if name = "Browse"
        newNode = build_Browse()
    else if name = "Search"
        newNode = build_Search()
    else if name = "Settings"
        newNode = build_Settings()
    else if name = "LoginPage"
        newNode = build_LoginPage()
    else if name = "ChannelPage"
        newNode = build_ChannelPage()
    else if name = "GamePage"
        newNode = build_GamePage()
    else if name = "VideoPlayer"
        newNode = build_VideoPlayer()
    else
        return invalid
    end if

    if newNode = invalid then return invalid

    ' Shared observer wiring
    newNode.observeField("backPressed", "onBackPressed")
    newNode.observeField("contentSelected", "onContentSelected")

    ' Tree placement
    if name = "GamePage" or name = "ChannelPage" or name = "VideoPlayer"
        m.top.appendChild(newNode)
    else
        m.top.insertChild(newNode, 1)
    end if

    return newNode
end function

' Tear down activeNode and any footprints (back-stack) so login/logout
' transitions don't leave stale, detached scenes wired up with observers.
sub teardownAllScenes()
    if m.activeNode <> invalid
        m.activeNode.unobserveField("backPressed")
        m.activeNode.unobserveField("contentSelected")
        m.activeNode.unobserveField("finished")
        m.activeNode.unobserveField("switchProfile")
        m.activeNode.unobserveField("addProfile")
        m.top.removeChild(m.activeNode)
        m.activeNode = invalid
    end if
    for each node in m.footprints
        if node <> invalid
            node.unobserveField("backPressed")
            node.unobserveField("contentSelected")
            node.unobserveField("finished")
            m.top.removeChild(node)
        end if
    end for
    m.footprints = []
end sub

sub onLoginFinished()
    m.addFromUser = invalid
    ' Fresh credentials: an in-flight check of the old ones must not clean them up.
    m.validateOauthToken = destroyTask(m.validateOauthToken, "response")
    saveProfile(get_setting("active_user", "$default$"))
    m.menu.updateUserIcon = true
    m.recentBar.reload = true
    if get_user_setting("device_code") = invalid
        m.getDeviceCodeTask = createApiTask("getRendezvouzToken", "handleDeviceCode")
    end if
    teardownAllScenes()
    m.activeNode = buildNode("Home")
    if m.activeNode <> invalid
        m.activeNode.setFocus(true)
    end if
end sub

sub onLogoutFinished()
    ensureAnonDeviceCode()
    m.menu.updateUserIcon = true
    m.recentBar.reload = true
    teardownAllScenes()
    ' Rebuild Settings so the logout option disappears
    m.activeNode = buildNode("Settings")
    if m.activeNode <> invalid
        m.activeNode.setFocus(true)
    end if
    if getProfiles().Count() > 0 then showProfilePicker(false)
end sub

sub showProfilePicker(atStartup as boolean)
    if m.picker <> invalid then return
    m.pickerAtStartup = atStartup
    m.pickerUser = get_setting("active_user", "$default$")
    m.picker = build_ProfilePicker()
    m.picker.observeField("profileSelected", "onProfileSelected")
    m.picker.observeField("addAccount", "onAddAccount")
    m.picker.observeField("backPressed", "onPickerBack")
    m.top.appendChild(m.picker)
    m.picker.setFocus(true)
end sub

' Rebuilds an open picker so it no longer lists a profile that was just cleaned up.
sub refreshProfilePicker()
    if m.picker = invalid then return
    ' The picker's Remove dialog belongs to the old picker; close it with it.
    if m.top.dialog <> invalid then m.top.dialog.close = true
    atStartup = m.pickerAtStartup
    pickerUser = m.pickerUser
    closeProfilePicker()
    showProfilePicker(atStartup)
    m.pickerUser = pickerUser
end sub

sub closeProfilePicker()
    if m.picker = invalid then return
    m.picker.unobserveField("profileSelected")
    m.picker.unobserveField("addAccount")
    m.picker.unobserveField("backPressed")
    m.top.removeChild(m.picker)
    m.picker = invalid
end sub

sub onProfileSelected()
    set_setting("active_user", m.picker.profileSelected)
    if get_setting("active_user", "$default$") <> "$default$" and get_user_setting("access_token") = invalid
        ' Credentials are gone (e.g. cleaned up as expired): drop the profile and keep the picker open.
        cleanUserData()
        refreshProfilePicker()
        return
    end if
    closeProfilePicker()
    onLoginFinished()
    if get_setting("active_user", "$default$") <> "$default$" then validateActiveUser(true)
    showChangelogDialog()
end sub

sub onPickerBack()
    closeProfilePicker()
    if m.pickerAtStartup
        m.top.exitApp = true
    else if m.activeNode = invalid or m.pickerUser <> get_setting("active_user", "$default$")
        onLoginFinished()
    else
        m.activeNode.setFocus(true)
    end if
end sub

' Starts a fresh login without touching saved accounts; Back restores the previous user.
sub onAddAccount()
    closeProfilePicker()
    m.addFromUser = get_setting("active_user", "$default$")
    deviceCode = get_user_setting("device_code")
    set_setting("active_user", "$default$")
    m.recentBar.reload = true
    if deviceCode <> invalid then set_user_setting("device_code", deviceCode)
    teardownAllScenes()
    m.activeNode = buildNode("LoginPage")
    if m.activeNode <> invalid then m.activeNode.setFocus(true)
end sub

sub onCancelAddAccount()
    set_setting("active_user", m.addFromUser)
    m.addFromUser = invalid
    teardownAllScenes()
    showProfilePicker(m.pickerAtStartup = true)
end sub

sub onSwitchProfile()
    showProfilePicker(false)
end sub

' Same LoginPage the top-bar button opens; Back returns to Settings via footprints.
sub onAddProfile()
    ' Settings fires addProfile twice for one OK press (key handler + itemSelected); open one login page.
    if m.activeNode = invalid or m.activeNode.id = "LoginPage" then return
    ' buildNode puts LoginPage under Settings, so hide Settings until Back restores it.
    m.activeNode.visible = false
    m.footprints.push(m.activeNode)
    m.activeNode = invalid
    m.activeNode = buildNode("LoginPage")
    if m.activeNode <> invalid then m.activeNode.setFocus(true)
end sub

sub onMenuSelection()
    menuItem = focusedMenuItem()
    isFirstLoad = (m.activeNode = invalid)
    ' If user is already logged in, show them their user page
    if menuItem = "LoginPage" and get_setting("active_user", "$default$") <> "$default$"
        content = createObject("roSGNode", "TwitchContentNode")
        content.streamerDisplayName = get_user_setting("display_name")
        content.streamerLogin = get_user_setting("login")
        content.streamerId = get_user_setting("id")
        content.streamerProfileImageUrl = get_user_setting("profile_image_url")
        content.contentType = "STREAMER"
        m.activeNode.contentSelected = content
    else
        if m.menu.focusedChild = invalid then return
        if m.activeNode <> invalid and m.activeNode.id.toStr() <> menuItem
            m.top.removeChild(m.activeNode)
            m.activeNode = invalid
        end if
        if m.activeNode = invalid
            m.activeNode = buildNode(menuItem)
            if m.activeNode = invalid then return
        end if
        m.activeNode.setfocus(true)
        if isFirstLoad
            showChangelogDialog()
        end if
        showRemoteMessage()
    end if
end sub

sub onRecentSelected()
    content = m.recentBar.contentSelected
    if content = invalid then return

    ' Ensure bar focus state is cleared regardless of which code path triggered this
    m.recentBar.itemHasFocus = false
    openChannelPage(content)
end sub

' Roku deep link: contentId is a Twitch channel login. Opens that channel's page.
sub onDeepLink()
    args = m.top.deepLink
    if args = invalid or args.contentId = invalid then return
    login = LCase(args.contentId.toStr().trim())
    if login = "" then return

    ' Stop any playing video before navigating, the same way Back would.
    if m.activeNode <> invalid and m.activeNode.id = "VideoPlayer"
        m.top.removeChild(m.activeNode)
        m.activeNode = invalid
        if m.footprints.Count() > 0 then m.activeNode = m.footprints.pop()
    end if

    content = CreateObject("roSGNode", "TwitchContentNode")
    content.contentType = "LIVE"
    content.streamerLogin = login
    content.streamerDisplayName = login
    openChannelPage(content)
end sub

sub openChannelPage(content as object)
    if m.activeNode <> invalid
        ' Save focus before pushing
        focused = lastFocusedChild(m.activeNode)
        if focused <> invalid and focused.id <> m.activeNode.id
            m.activeNode.lastFocus = focused
        else
            m.activeNode.lastFocus = invalid
        end if
        m.footprints.push(m.activeNode)
        m.activeNode = invalid
    end if
    m.activeNode = buildNode("ChannelPage")
    if m.activeNode = invalid then return
    m.activeNode.contentRequested = content
    m.activeNode.setFocus(true)
end sub

sub onContentSelected()
    if m.activeNode = invalid or m.activeNode.contentSelected = invalid then return
    id = invalid
    if m.activeNode.contentSelected.contentType = "STREAMER"
        id = "ChannelPage"
    else if m.activeNode.contentSelected.contentType = "GAME"
        id = "GamePage"
    else if m.activeNode.contentSelected.contentType = "LIVE" or m.activeNode.contentSelected.contentType = "VOD" or m.activeNode.contentSelected.contentType = "USER"
        id = "ChannelPage"
    end if
    if m.activeNode.playContent = true
        id = "VideoPlayer"
        ' One-shot: a scene reused after Back must not turn its next selection into playback.
        m.activeNode.playContent = false
    end if
    holdContent = m.activeNode.contentSelected.getFields()
    content = createObject("roSGNode", "TwitchContentNode")
    setTwitchContentFields(content, holdContent)
    if m.activeNode <> invalid
        ' Save focus before pushing
        focused = lastFocusedChild(m.activeNode)
        if focused <> invalid and focused.id <> m.activeNode.id
            m.activeNode.lastFocus = focused
        else
            m.activeNode.lastFocus = invalid
        end if
        m.footprints.push(m.activeNode)
        m.activeNode = invalid
    end if
    if m.activeNode = invalid
        m.activeNode = buildNode(id)
        if m.activeNode = invalid then return
    end if
    m.activeNode.contentRequested = content
    m.activeNode.setfocus(true)
end sub

sub onBackPressed()
    if m.activeNode.backPressed = invalid or not m.activeNode.backPressed then return
    if m.activeNode.id = "LoginPage" and get_setting("active_user", "$default$") = "$default$"
        ' A cancelled login may have stored its token in $default$ already; anonymous never has one.
        unset_user_setting("access_token")
    end if
    if m.addFromUser <> invalid and m.activeNode.id = "LoginPage"
        onCancelAddAccount()
        return
    end if
    if m.footprints.Count() > 0
        leftPlayer = false
        if m.activeNode <> invalid
            leftPlayer = (m.activeNode.id = "VideoPlayer")
            m.top.removeChild(m.activeNode)
        end if
        m.activeNode = m.footprints.pop()
        m.activeNode.visible = true
        ' Back from playback: the watch position changed, so reload Home regardless of its 30 s guard
        if leftPlayer and m.activeNode.subtype() = "Following" then m.activeNode.refreshNow = true
        ' Restore focus to previously focused child if available
        if m.activeNode.lastFocus <> invalid
            m.activeNode.lastFocus.setFocus(true)
        else
            m.activeNode.setFocus(true)
        end if
        if focusedMenuItem() = "LoginPage"
            m.menu.setFocus(true)
        end if
    else
        m.menu.setFocus(true)
    end if
end sub

' The last sidebar channel was removed; focus goes back to the tab bar.
sub onRecentEmpty()
    m.recentBar.itemHasFocus = false
    m.menu.setFocus(true)
end sub

function onKeyEvent(key, press) as boolean
    if not press then return false
    if m.activeNode = invalid then return false

    if key = "replay"
        return true
    end if

    if key = "options"
        target = followTargetFromPage()
        if target = invalid then return false
        if target.vodId <> invalid
            startContinueMenu(target)
        else if isFollowAvailable()
            startFollowFlow(target.login, target.name)
        else
            return false
        end if
        return true
    end if

    if key = "up"
        if m.activeNode.id <> "GamePage" and m.activeNode.id <> "ChannelPage" and m.activeNode.id <> "VideoPlayer"
            m.recentBar.itemHasFocus = false
            m.menu.setFocus(true)
        end if
        return true
    end if

    if key = "down"
        m.activeNode.setFocus(true)
        return true
    end if

    if key = "left"
        if m.activeNode.id <> "GamePage" and m.activeNode.id <> "ChannelPage" and m.activeNode.id <> "VideoPlayer"
            m.recentBar.setFocus(true)
            m.recentBar.itemHasFocus = true
            return true
        end if
    end if

    if key = "right"
        if m.recentBar.itemHasFocus = true
            m.recentBar.itemHasFocus = false
            m.activeNode.setFocus(true)
            return true
        end if
    end if

    return false
end function

sub onDestroy()
    destroyFollow()
    m.remoteConfigTask = destroyTask(m.remoteConfigTask, "result")
    if m.remoteMessageDialog <> invalid
        m.remoteMessageDialog.unobserveField("buttonSelected")
        m.remoteMessageDialog.unobserveField("wasClosed")
        m.remoteMessageDialog = invalid
    end if
    if m.changelogDialog <> invalid
        m.changelogDialog.unobserveField("buttonSelected")
        m.changelogDialog.unobserveField("wasClosed")
        m.changelogDialog = invalid
    end if
    if m.recentBar <> invalid
        m.recentBar.unobserveField("contentSelected")
        m.recentBar.unobserveField("becameEmpty")
    end if
    if m.menu <> invalid
        m.menu.unobserveField("buttonSelected")
    end if
    if m.activeNode <> invalid
        m.activeNode.unobserveField("backPressed")
        m.activeNode.unobserveField("contentSelected")
        m.activeNode.unobserveField("finished")
    end if
    for each node in m.footprints
        if node <> invalid
            node.unobserveField("backPressed")
            node.unobserveField("contentSelected")
            node.unobserveField("finished")
        end if
    end for
    m.validateOauthToken = destroyTask(m.validateOauthToken, "response")
    m.getDeviceCodeTask = destroyTask(m.getDeviceCodeTask, "response")
    m.anonDeviceCodeTask = destroyTask(m.anonDeviceCodeTask, "response")
    closeProfilePicker()
end sub
