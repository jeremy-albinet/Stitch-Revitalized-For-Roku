# TODO

## Medium

- [ ] Hard-coded FHD geometry in CustomVideo/StitchVideo brs (1480/1800/1660/940 etc.) should read constants.
- [ ] With chat on, player controls/time labels stay centered on 1920 instead of the 1600 video; thumbnail clamp also ignores chat.
- [ ] FHD texture memory not measured on 512 MB devices (r2d2_bitmaps / chanperf).
- [ ] In-player "Lower latency" toggle, next to the quality picker (reuses exitPlayer + playContent, costs a 2-3 s rebuffer per flip). Do it after the VOD quality picker merges.

## Low

- [ ] Recovery paths in VideoPlayer (`change_quality`, `force_lower_quality`, `reduce_quality`) write a quality *label* into `qualityChangeRequest`, which both players declare as an Integer, and never set `QualityChangeRequestFlag`, so the handler never runs. Dead since before the VOD picker. Either wire them to the flag with a real metadata index, or delete them.
- [ ] Clips get no quality picker: the clip branch of `GetTwitchContent.main()` returns before `m.top.metadata` is ever set, so `qualityOptions` is empty. Expose the signed clip renditions if we want the picker there.

- [ ] Settings titles use 3 leading spaces as padding (LabelList ignores textHorizOffset). Proper fix: custom item component.
- [ ] CustomVideo and StitchVideo carry duplicated overlay edits; consolidate.
- [ ] "LIVE" badge text is not via tr() and its color is a literal.
- [ ] AGENTS.md mentions FollowedStreamsBar (now RecentlyWatchedBar).
- [ ] `settingsPersistence.spec.bs` writes and deletes the real `playback.lowLatency` key in the `$default$` section, so running `npm test` on a device turns the user's Low latency setting off. Use a test-only key, or save and restore the value.
- [ ] `keepBreakCount` keys its break ledger by playback session and counts marks below each track's own `pl.first`, so a split stream's audio and video lists can be served different `#EXT-X-DISCONTINUITY-SEQUENCE` values when their refreshes straddle an ad break (`components/Tasks/DemuxHls.brs:360`, reached from `DemuxServer.brs:325`). Pre-dates the low-latency relay; check on a real ad break before trusting either number.
