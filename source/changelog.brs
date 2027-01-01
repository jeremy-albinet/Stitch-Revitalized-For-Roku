' Changelog entries keyed by version string ("major.minor.build").
' Add a new entry here with every release.
' Versions are displayed in ascending order; multiple versions are shown when the user skipped an update.
function getChangelog() as object
    return {
        "3.4.0": [
            "New: Low latency setting - stay about 12 seconds closer to the live broadcast. Turn it on in Settings, or from the Quality button while you watch",
            "New: Pick the video quality on replays and clips, not just live streams",
            "Improved: Add Profile and Switch Profile are now at the top of Settings",
            "Fix: Russian and other Cyrillic stream titles and chat messages show properly instead of empty boxes",
            "Fix: Watching while logged out no longer resets your settings",
            "Fix: A stream that fails to start now recovers instead of showing a Stream Error",
            "Fix: Changing quality on a replay keeps your place instead of jumping"
        ],
        "3.3.0": [
            "New: Chat replays along with the video when you watch a VOD",
            "New: Muted parts of a VOD are marked in red on the progress bar",
            "Fix: VODs start right away instead of getting stuck between loading and buffering",
            "Fix: The jump-to-time keyboard moves to Go when you press OK",
            "Fix: The app no longer closes by itself while the left sidebar refreshes"
        ],
        "3.2.0": [
            "New: Several Twitch accounts on one Roku - add and switch them in Settings > Switch Profile",
            "New: Following is now Home, with a Continue Watching row that picks up where you left off, here or on twitch.tv",
            "New: Press * on a channel to follow or unfollow it, or on a Continue Watching video to remove it",
            "New: Categories you follow now show up on Home",
            "New: Category pages keep loading more streams as you scroll down",
            "New: Stream Language setting - show only streams in your language on category pages",
            "Fix: The app no longer closes by itself on the Following page",
            "Fix: After you log out, Browse and Home load right away",
            "Fix: Selecting an offline channel opens its page instead of an error"
        ],
        "3.1.0": [
            "Fix: Streams no longer freeze about 30 seconds after an ad break",
            "Fix: A stream that froze no longer replays the ads when it recovers",
            "Fix: When a stream ends, you go back to the page you came from",
            "New: Remove or pin channels in the left sidebar (press * on a channel)",
            "New: A setting to turn chat off",
            "New: The Following list refreshes when you come back to it and every 2 minutes",
            "Improved: Browse now shows Featured and Categories; pick a category to see its live channels"
        ],
        "3.0.0": [
            "New: Full 1080p rendering throughout the app - sharper text and more content on screen",
            "New: Enhanced Broadcasting streams now play out of the box, with the built-in splitter on by default",
            "Improved: Larger stream tiles, channel names and titles, easier to read from the couch",
            "Improved: Bigger video player controls and a roomier control bar",
            "Fix: Replays and previous broadcasts resume where you left off"
        ]
    }
end function

' Returns a sorted list of version strings present in the changelog AA,
' ordered from oldest to newest (ascending semver).
function getSortedChangelogVersions(changelog as object) as object
    versions = []
    for each v in changelog
        versions.push(v)
    end for

    ' Bubble sort ascending by semver
    n = versions.count()
    for i = 0 to n - 2
        for j = 0 to n - 2 - i
            if compareVersions(versions[j], versions[j + 1]) > 0
                tmp = versions[j]
                versions[j] = versions[j + 1]
                versions[j + 1] = tmp
            end if
        end for
    end for

    return versions
end function

' Returns -1 / 0 / 1 for a < b / a = b / a > b.
function compareVersions(a as string, b as string) as integer
    pa = parseVersion(a)
    pb = parseVersion(b)
    if pa.major <> pb.major then return sgn(pa.major - pb.major)
    if pa.minor <> pb.minor then return sgn(pa.minor - pb.minor)
    if pa.build <> pb.build then return sgn(pa.build - pb.build)
    return 0
end function

function parseVersion(v as string) as object
    parts = v.tokenize(".")
    major = 0
    minor = 0
    build = 0
    if parts.count() > 0 then major = parts[0].toInt()
    if parts.count() > 1 then minor = parts[1].toInt()
    if parts.count() > 2 then build = parts[2].toInt()
    return { major: major, minor: minor, build: build }
end function
