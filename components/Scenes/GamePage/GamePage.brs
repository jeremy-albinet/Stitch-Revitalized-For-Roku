sub init()
    m.top.backgroundColor = m.global.constants.colors.hinted.grey1
    m.top.observeField("focusedChild", "onGetfocus")
    ' m.top.observeField("itemFocused", "onGetFocus")
    m.rowlist = m.top.findNode("homeRowList")
    m.rowlist.ObserveField("itemSelected", "handleItemSelected")
    m.rowlist.observeField("rowItemFocused", "onItemFocused")
    m.cursor = ""
    m.hasMore = false
    m.loadingMore = false
    m.seenLogins = {}
end sub

sub updatePage()
    m.top.pageTitle = m.top.contentRequested.gameName
    m.GetContentTask = createApiTask("getGameDirectoryQuery", "handleRecommendedSections", {
        params: { gameAlias: m.top.contentRequested.gameName }
    })
end sub

' partialRow: the last, still short row of the grid when appending a next page. It is already in
' the RowList content, so it is filled in place and never added to the returned collection.
function buildContentNodeFromShelves(streams, partialRow = invalid)
    itemsPerRow = getStreamTile().perRow
    contentCollection = createObject("RoSGNode", "ContentNode")
    row = partialRow
    if row = invalid then row = createObject("RoSGNode", "ContentNode")
    for i = 0 to (streams.count() - 1) step 1
        stream = streams[i]
        if stream = invalid or stream.node = invalid or stream.node.broadcaster = invalid then continue for
        ' Live order shifts between page requests, so a stream can come back on the next page.
        login = stream.node.broadcaster.login
        if login <> invalid
            if m.seenLogins.doesExist(login) then continue for
            m.seenLogins[login] = true
        end if
        row.title = ""
        rowItem = createObject("RoSGNode", "TwitchContentNode")
        rowItem.contentId = stream.node.Id
        rowItem.contentType = "LIVE"
        rowItem.previewImageURL = Substitute("https://static-cdn.jtvnw.net/previews-ttv/live_user_{0}-{1}x{2}.jpg", stream.node.broadcaster.login, "1280", "720")
        rowItem.contentTitle = stream.node.broadcaster.broadcastSettings.title
        rowItem.viewersCount = stream.node.viewersCount
        rowItem.streamerDisplayName = stream.node.broadcaster.displayName
        rowItem.streamerLogin = stream.node.broadcaster.login
        rowItem.streamerId = stream.node.broadcaster.id
        rowItem.streamerProfileImageUrl = stream.node.broadcaster.profileImageURL
        ' rowItem.gameDisplayName = stream.node.game.displayName
        ' rowItem.Title = stream.node.broadcaster.broadcastsettings.title
        ' rowItem.secondaryTitle = stream.node.broadcaster.displayName
        ' rowItem.HDPosterUrl = Substitute("https://static-cdn.jtvnw.net/previews-ttv/live_user_{0}-{1}x{2}.jpg", stream.node.broadcaster.login, "1280", "720")
        ' rowItem.ShortDescriptionLine1 = stream.node.viewersCount
        ' rowItem.ShortDescriptionLine2 = stream.node.game.displayName
        row.appendChild(rowItem)
        if row.getChildCount() = itemsPerRow
            if partialRow = invalid then contentCollection.appendChild(row)
            partialRow = invalid
            row = createObject("RoSGNode", "ContentNode")
        end if
    end for
    ' Keep the last, partly filled row: small categories have fewer streams than one row.
    if partialRow = invalid and row.getChildCount() > 0
        contentCollection.appendChild(row)
    end if
    return contentCollection
end function


sub updateRowList(contentCollection)
    rowItemSize = []
    showRowLabel = []
    rowHeights = []
    for each row in contentCollection.getChildren(contentCollection.getChildCount(), 0)
        hasRowLabel = row.title <> ""
        showRowLabel.push(hasRowLabel)
        config = getRowConfig(row.getchild(0).contentType, hasRowLabel)
        if config <> invalid
            rowItemSize.push(config.itemSize)
            rowHeights.push(config.rowHeight)
        end if
    end for
    m.rowList.rowHeights = rowHeights
    m.rowlist.showRowLabel = showRowLabel
    m.rowlist.rowItemSize = rowItemSize
    m.rowlist.content = contentCollection
    m.rowlist.numRows = contentCollection.getChildCount()
end sub


sub handleRecommendedSections()
    rsp = m.GetContentTask.response
    if rsp = invalid then return
    m.seenLogins = {}
    contentCollection = buildContentNodeFromShelves(rsp.edges)
    updateRowList(contentCollection)
    m.top.findNode("emptyLabel").visible = contentCollection.getChildCount() = 0
    saveCursor(rsp)
end sub

sub saveCursor(rsp)
    m.hasMore = rsp.hasNextPage = true
    m.cursor = rsp.cursor
end sub

' Fetch the next page when focus is within 3 rows of the end of the grid.
sub onItemFocused()
    if not m.hasMore or m.loadingMore or m.rowlist.content = invalid then return
    focused = m.rowlist.rowItemFocused
    if focused = invalid or focused.count() < 2 then return
    rows = m.rowlist.content.getChildCount()
    if rows >= 25 then return ' row cap: keeps node count bounded on 512 MB sticks
    if rows - focused[0] > 3 then return
    m.loadingMore = true
    m.moreTask = destroyTask(m.moreTask, "response")
    m.moreTask = createApiTask("getGameDirectoryQuery", "onMoreResponse", {
        params: { gameAlias: m.top.contentRequested.gameName },
        cursor: m.cursor
    })
end sub

' A failed fetch (invalid) leaves the grid as is; the next focus move near the end retries.
sub onMoreResponse()
    m.loadingMore = false
    rsp = m.moreTask.response
    if rsp = invalid or rsp.edges = invalid then return
    content = m.rowlist.content
    if content = invalid then return
    partialRow = invalid
    lastRow = content.getChild(content.getChildCount() - 1)
    if lastRow <> invalid and lastRow.getChildCount() < getStreamTile().perRow then partialRow = lastRow
    newRows = buildContentNodeFromShelves(rsp.edges, partialRow)
    saveCursor(rsp)
    count = newRows.getChildCount()
    if count = 0 then return
    config = getRowConfig("LIVE", false)
    if config = invalid then return
    ' Arrays read back from RowList fields are not resizable on Roku OS 16: copy before pushing.
    sizes = []
    sizes.append(m.rowlist.rowItemSize)
    heights = []
    heights.append(m.rowlist.rowHeights)
    labels = []
    labels.append(m.rowlist.showRowLabel)
    for i = 1 to count
        sizes.push(config.itemSize)
        heights.push(config.rowHeight)
        labels.push(false)
    end for
    content.appendChildren(newRows.getChildren(count, 0))
    m.rowlist.rowItemSize = sizes
    m.rowlist.rowHeights = heights
    m.rowlist.showRowLabel = labels
    m.rowlist.numRows = content.getChildCount()
end sub

sub handleItemSelected()
    if m.rowlist.content = invalid then return
    if m.rowlist.rowItemSelected = invalid then return
    if m.rowlist.rowItemSelected.count() < 2 then return
    selectedRow = m.rowlist.content.getchild(m.rowlist.rowItemSelected[0])
    selectedItem = selectedRow.getChild(m.rowlist.rowItemSelected[1])
    m.top.contentSelected = selectedItem
end sub

sub onGetFocus()
    if m.rowlist.focusedChild = invalid
        m.rowlist.setFocus(true)
    else if m.rowlist.focusedChild.id = "homeRowList"
        m.rowlist.focusedChild.setFocus(true)
    end if
    updateRowListFocusFeedback()
end sub

' Hide the RowList focus rectangle when focus leaves the scene; restore on return.
sub updateRowListFocusFeedback()
    if m.rowlist = invalid then return
    m.rowlist.drawFocusFeedback = m.top.focusedChild <> invalid and m.top.focusedChild.id = "homeRowList"
end sub

sub onDestroy()
    m.top.unobserveField("focusedChild")
    m.rowlist.unobserveField("itemSelected")
    m.rowlist.unobserveField("rowItemFocused")
    m.GetContentTask = destroyTask(m.GetContentTask, "response")
    m.moreTask = destroyTask(m.moreTask, "response")
end sub

function onKeyEvent(key as string, press as boolean) as boolean
    if press
        ? "Home Scene Key Event: "; key
        if key = "back"
            m.top.backPressed = true
            return true
        end if
    end if
    return false
end function
