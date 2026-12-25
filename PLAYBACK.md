# Playback engineering notes

[Build and test](MULTITASKING.md) · [Ownership](#ownership-and-cleanup) ·
[Files](#file-checks) · [Memory](#block-mapping) · [Timing](#queue-and-clock) ·
[Controls](#foreground-controls) · [Exit](#finish-and-break) · [Limits](#test-limits)

## Ownership and cleanup

A forced kill skips the player’s signal handler. Level II still closes its
paths. [Control](cctsound.asm#L72) identifies the owner by **system path address** because
different processes can use the same local path number.

```text
Start   fork loader → open /cctq → collect loader
Play    owner → CCTMan → CCTOut ← OS-9 Clock
Exit    last close → mute → remove timer and IRQ → free blocks
```

- [CCT_OPEN_SOUND](cct_os9.asm#L2453) forks the [loader](cctload.asm). Its primary link holds
  the group until IOMan links the [manager](cctman.asm), driver and
  [descriptor](cctq.asm). OS-9 drops the link on exit, even after a kill.
- Keeping `cctsound` separate saves a system mapping. Bundling it with the
  player caused error 237. The status-only manager saves a 256-byte SCF
  buffer. On a busy GShell desktop, that page can decide whether DIR works.
- [RetryOpen](cct_os9.asm#L2476) retries only 207, up to 16 attempts total. A signal ends the
  wait. Shell keeps the error and the player keeps the signal.
- [CCT_Launch](cctlifetime.inc#L23) forks a foreground worker. [Open](cctsound.asm#L87) verifies its parent and
  transfers ownership in one call. The waiting launcher’s old path loses
  control. With `&`, the original command remains the decoder.
- [Close](cctman.asm#L58) calls [Shutdown](cctsound.asm#L200) on the owning path’s last close. Flags, queue
  slots and song bits clear as resources return, so final detach is safe.

| Interruption | Result |
|---|---|
| Before open | No sound path exists. An orphaned loader exits or times out. |
| After open, before the player stores the path | The kernel already knows which path to close. |
| Worker dies before transfer | The launcher exits and closes its own path. |
| Worker dies after transfer | OS-9 closes the worker’s path and the driver mutes. |
| Launcher exits after Finish | The worker retains sound until the track ends. |

In Shell+, use `W` to collect a finished background job. An uncollected
child can occupy the last descriptor slot. `W` can block if no child has exited.

## File checks

[ProbeFile](cctbrowse.inc#L656) checks a selection before stopping the current song. The loader
checks again on open. A valid header cannot guarantee valid commands.

| Input | Rule |
|---|---|
| VGM | [CCT_CheckVGM](cct_os9.asm#L992) uses the actual read count and SS.Size. Before 1.50 or with a zero offset, music starts at `$40`. Otherwise add the offset to `$34`. Reject wrap, starts below `$40` and empty music. |
| Clocks | [CCT_VGMClock](cct_os9.asm#L1207) requires all four bytes before both the read limit and music start. This excludes stale data and command bytes. |
| Loop | [VGM_CheckLoop](cct_os9.asm#L1097) requires a target inside the music. For endless play, [CCT_Repeat](cct_os9.asm#L1835) also requires a positive wait on each pass. |
| GD3 | [VGM_CheckTag](cct_os9.asm#L1036) reserves the 12-byte header. [EXTRACT_GD3_TAG_INFO](cct_os9.asm#L3912) checks the signature and payload length against the file. |
| CCT | [CCT_CheckHeader](cct_os9.asm#L1247) checks the chip and nonzero block count. After the 6,656-byte header, every declared block needs at least one byte. Accept a short last block and ignore trailing padding. |

For `loop.vgm`, `$34` + `$4C` and `$1C` + `$64` both give `$80`. The loop starts
at music byte zero. A file ending at `$80` has no music.

[EXTRACT_GD3_TAG_INFO_READ_WORD](cct_os9.asm#L3994) checks cancellation and bounds before each
two-byte read, even while skipping text. Check carry first. On success Z
marks the terminator. On failure B holds the error or zero for cancellation.
[EXTRACT_GD3_TAG_INFO_COPY_STRING](cct_os9.asm#L4029) reserves CR, LF and NUL, then reads past
any excess text to the terminator so the next field stays aligned.

[CCT_PrintSlot](cct_os9.asm#L4241) edits a process-local copy. Launcher and worker share
reentrant code. [PRINT_VGM_CLOCK](cct_os9.asm#L4251) needs 33 bytes including NUL or a
ten-digit clock can overwrite the first playlist path.

### M3U

Direct playback and Browse use [LOAD_PLAYLIST_ENTRIES](cct_os9.asm#L3627). It owns the open
path until success, error or cancellation. [PlaylistRead](cct_os9.asm#L3782) checks BREAK
before each read, including long comments. A pending disk call can finish.

- Require `#EXTM3U` followed by CR. Use one path per line. The last CR
  is optional. Skip blank lines and lines beginning with `#`.
- [PlaylistTrim](cct_os9.asm#L3673) removes trailing spaces and tabs. [PlaylistCheckByte](cct_os9.asm#L3690)
  rejects NUL, bytes `$01`–`$20` and high-bit bytes.
- [PlaylistParse](cct_os9.asm#L3713) calls `F$PrsNam` for each ordinary component (29 characters
  maximum). [PlaylistDots](cct_os9.asm#L3733) handles dot directories. Require a slash or end
  of line after each name. Otherwise RBF could open `song.vgm` for
  `song.vgm,junk`.
- [PlaylistCount](cct_os9.asm#L3755) limits input to 254 bytes before CR, including padding.
  Pack 1–255 paths in 1,024 bytes including each CR. The final zero has
  its own byte.
- Direct playback resolves relative paths from the data directory. [CCT_SelectList](cctbrowse.inc#L1583) resolves
  relative entries from the list’s folder in Browse. [JoinPath](cctbrowse.inc#L606) counts the
  prefix toward the path limit. Stage the list in idle seek storage and
  check the first song before replacing the active list.

[CCT_FileFailure](cct_os9.asm#L2605) saves OS-9 errors before cleanup. A missing file returns
216. A format complaint alone leaves status zero on clean exit.
Browse rejects just the candidate and clears the message on movement.
[CCT_LOAD_ERROR](cct_os9.asm#L2619) ends the list on load failure.

## Block mapping

[CCT_READ_BLOCK](cct_os9.asm#L2879) shares one path for VGM and CCT. Allocate, map, read,
then unmap. Keep physical ownership separate from temporary addresses.

- [SongBlock](cctsound.asm#L965) records `F$AllRAM`’s result in the driver’s 32-byte bitmap
  before returning. A kill cannot strand the allocation. Block 19 sets
  bit 3 of byte 2. The player’s map holds 255 entries plus a zero terminator.
- [CCT_MAP_SONG](cct_os9.asm#L1972) checks the index and offset, even when a loop reuses the
  current mapping. Preserve OS-9’s returned base for `F$ClrBlk`.
- [CCT_MapLower](cct_os9.asm#L2939) keeps `$E000` occupied while requesting a lower mapping,
  then releases the top slot. Only 7,936 bytes precede I/O there.
  A song block needs 8,192 bytes and a queue block uses 8,000.
- Normally clear a queue mapping before [Publish](cctsound.asm#L428) and the song mapping
  before [EndSong](cctsound.asm#L996). If [CCT_ClearBlock](cct_os9.asm#L2972) fails, [CCT_UnmapFailed](cct_os9.asm#L2983) requests
  Stop and leaves /cctq open for `F$Exit`. The driver retains both lists
  until the process can no longer use the mappings.

[CCT_SOUND_ERROR](cct_os9.asm#L2429) preserves the first service error through cleanup.
Cancellation has a separate latch, so BREAK cannot hide a failed Stop.
[CCT_PAUSE](cct_os9.asm#L2349) treats an interrupted sleep with cancellation pending as a
request to recheck that latch.

## Queue and clock

Each of 24 blocks holds 1,600 five-byte records. The queue can use
192 KiB in addition to the song. A borrowed block stays private until
[CCT_PUBLISH](cct_os9.asm#L2239) clears its mapping and hands it to the driver.

| Start condition | Reason |
|---|---|
| Full queue or final block | Keep a reserve against slow disk reads. |
| Endless score with 180 decoded ticks since publication | [CCT_WAIT_SAMPLES](cct_os9.asm#L2034) adds a timed slice so a sustained note can start without filling 24 blocks. |
| Resume with at least 180 ticks at a full block boundary | [CCT_StartQueue](cct_os9.asm#L2259) starts early while the producer refills. A long stall can still empty the queue. |

[CCT_OPL_MORE](cct_os9.asm#L2135) groups consecutive writes to one bank at one deadline.
In `5F 40 10  5F 41 11  62` both writes reach bank 1 in order. The decoder
then counts the 735-sample wait once. Split commands and the last record
slot use the regular reader.

[IRQ](cctsound.asm#L489) handles at most 22 records per pass, including markers. [Copy](cctsound.asm#L693) takes
up to eight at a time and restores system slot 5 before using the stack.
The private clock packet counts down to future deadlines. A full pass
leaves work for the next tick. An empty running queue mutes and reports 246.

### Late notes

[CheckTime](cctsound.asm#L524) keeps writes in order. On time, serve one deadline. One to
three ticks late, allow adjacent deadlines. Further behind, clear older
work through two ticks before the clock. Keep the 22-record bound.

Suppose key-on at 10 and key-off at 14 are both waiting at tick 14.
Sending both now would swallow the note. [Space](cctsound.asm#L614) holds the key-off until
tick 17, preserving about 50 of 67 ms. The next retry gets one tick to
prevent successive delays. Other channels share this rule. Very late
writes can still coincide.

### Repeating rests

[CCT_GroupRest](cct_os9.asm#L1887) measures one complete write-free pass, including the change
in sample remainder. Limit measurement to 88 ticks to keep the calculation
in 16 bits. A write or timed slice ends the shortcut.

[CCT_RestSpan](cct_os9.asm#L1945) doubles sub-tick rests until a group spans one tick.
A 735-sample rest needs two passes. A 736-sample rest needs one.
[CCT_PlayRest](cct_os9.asm#L1921) reuses the measured wait across block boundaries. Finish
can stop at the next group boundary. BREAK can interrupt between groups.

### Mega Mini routing

[DETECT_OPL_CHIP](cct_os9.asm#L3292) probes virtual slot 5 after the path has an owner.
[WriteChip](cctsound.asm#L757) restores the live MPI slot (`$FF7F`) after each transaction so
other devices can use the bus.

[ReadRoute](cctsound.asm#L869) separates the low three audio bits of `$FF42` in virtual slot 16
from the timer and interrupt bits. [Prepare](cctsound.asm#L316) changes `$C2` to `$C4` for OPL.
If another client then clears bit 7, [RestoreRoute](cctsound.asm#L844) changes `$44` to `$42`
after mute. Leave a changed audio source alone. Skip `$FF42` without a Mega Mini.

## Foreground controls

[CCT_Interactive](cctpanel.inc#L50) requires a waiting parent, keyboard and sized window.
Otherwise [CCT_PLAIN](cct_os9.asm#L1476) leaves input to Shell. Both paths use the same decoder.
[ReadStatus](cctsound.asm#L178) gives the panel the system clock byte in A, ready count and
state in X, and playback tick in Y. The decoder can be seconds ahead.

### CCT progress

CCT has no sample total. For short songs [CCT_Duration](cctseek.inc#L407) gets the total
at the first end marker. Fourteen blocks hold at most 38,229 three-byte
writes, below the queue’s 38,400 records. Revisit [CCT_BeginDuration](cctpanel.inc#L77) if
queue capacity changes.

From 15 blocks, foreground loads count waits before each unmap. This costs
startup CPU time without extra disk reads or IRQ work. [CCT_MeasureBlock](cctpanel.inc#L103)
carries split operands and fractions across reads. For example, `61 DF | 02`
adds 735 samples. Round up at the first `$66` and ignore padding.
[CCT_PanelStart](cctpanel.inc#L231) retains the total through Browse and seek. A VGM with no
sample total can show elapsed time alone until decoding finishes.

### Arrow keys and refill

[CCT_Held](cctseek.inc#L28) samples SS.KySns. Each five-second preview step
requires at least 18 clock ticks while the arrow stays down. [CCT_Arrow](cctseek.inc#L10) treats two buffered repeats without an observed
release as a hold. Rapid taps can look like one hold.

[SeekRelease](cctseek.inc#L108) snapshots the pending count. [PanelFetch](cctpanel.inc#L484) consumes only matching
repeats within that count. For Right, Right, Down, Q it returns Down and
leaves Q queued. [OpenKeys](cctseek.inc#L597) opens one temporary SCF path per command, checks
the device and disables echo only there. A kill leaves Shell’s echo intact.
[KeyClose](cctseek.inc#L643) closes it before dispatch, then uses a zero-byte stdin read to
restore VTIO’s last reader without taking a key. SS.Ready alone cannot do that.

[CCT_MID_BLOCK](cct_os9.asm#L2317) polls between groups during long refills. Below 12 ready
blocks, [PanelRefill](cctpanel.inc#L408) handles Quit, Back, Stop and Finish. During reconstruction
it can also move through cached names. Defer disk reads and keep pending
keys in order until the full panel can run.

### Pause and seek

[CCT_SpaceKey](cctseek.inc#L857) mutes without freeing the loaded song or queue storage.
[CCT_PauseLoop](cctseek.inc#L883) sleeps between polls. Resume resets the queue and restores
the saved position, including the fraction of a second.

[CCT_SeekBegin](cctseek.inc#L137) decodes silently from the start into a private 1 KiB
register image. [SeekSecond](cctseek.inc#L285) checks input between seconds. [CCT_SeekRest](cctseek.inc#L251)
groups short rests until the last two ticks, then counts individual passes.
[CCT_RestoreImage](cctseek.inc#L331) queues the result at the target. Later positions take
longer to reach. Sustained notes may attack again.

[CCT_SeekPriority](cctseek.inc#L461) requests 140 only for a foreground worker at 128 during
time-sensitive work such as reconstruction, measured loads and paging.
[CCT_NormalPriority](cctseek.inc#L484) restores the prior priority. A refused boost costs time.

### Browse

- [CCT_Scan](cctbrowse.inc#L386) reads at most seven records initially. [BrowseShift](cctbrowse.inc#L1540) keeps the
  newer half of 96 cached names. [CCT_MoveMark](cctbrowse.inc#L1170) updates two cells within a page.
  [BrowseLast](cctbrowse.inc#L1437) trusts the endpoint only after EOF. A read error also closes
  the path.
- [CCT_Folder](cctbrowse.inc#L15) resolves dot directories on a copy. For `/h1/t/../song.vgm`
  Browse opens at `/h1`. Preserve relative parents and the absolute device root.
- [CCT_FindParent](cctbrowse.inc#L1687) tries the saved offset, then scans from the start if stale.
  [CCT_NameMatch](cctbrowse.inc#L566) compares whole names without case sensitivity. Leaving
  `/H1/T` highlights `t` in `/h1`.
- [CCT_FolderNext](cctbrowse.inc#L806) looks ahead on its own path. Moving the cursor leaves the
  next song unchanged. [CCT_Switch](cctbrowse.inc#L948) reopens the chosen song after cleanup.
- [CCT_IdleBrowse](cctbrowse.inc#L1278) keeps the sound path and reusable queue after the list
  ends. The chip is quiet and song blocks are free. **Q** exits directly.

## Finish and BREAK

[PanelAnswer](cctpanel.inc#L579) returns to the prior view on **B**. **S** waits for shutdown.
**F** leaves the current track with its worker and skips the rest of the list.

1. [CCT_FinishLoops](cctseek.inc#L198) preserves finite repeats. For endless play, [FinishLoop](cctsound.asm#L174)
   makes the next due loop marker act as End. A paused or seeking worker
   reaches its target before disabling jumps. [PanelFinishError](cctpanel.inc#L620) saves a
   failed request and stops with the console still attached.
2. [CCT_DetachShell](cctlifetime.inc#L123) closes stderr, stdout, then stdin. Until stdin closes,
   the worker handles BREAK. Afterward, the launcher owns the keyboard.
   [DetachTry](cctlifetime.inc#L137) rechecks the parent before each of four attempts. Only
   `E$USigP` retries, one clock tick apart. If notification fails, Shell waits for exit.
3. With no cancellation, [CCT_DetachSignal](cct_os9.asm#L3055) exits the launcher directly.
   A signal during that exit sends [CCT_SignalRecorded](cct_os9.asm#L3097) back to [LaunchWait](cctlifetime.inc#L66).
   [CCT_Forward](cctlifetime.inc#L89) retries pending-signal errors while the child is live.
   `F$Wait` collects the worker after sound teardown and preserves its status.
4. [SIGNAL_HANDLER_ABORT](cct_os9.asm#L3087) retains `S$Abort` across later interrupts.
   [CCT_LocalAbort](cct_os9.asm#L3119) keeps local requests separate. Only a recorded BREAK
   authorizes quit-byte cleanup. `S$Intrpt` alone leaves input untouched.

[CCT_ExitKeys](cct_os9.asm#L2842) allows a held seek arrow up to twelve two-tick sleeps to
release, then three ticks for a final scan. A longer hold can repeat in
Shell. [CCT_BreakTail](cctseek.inc#L685) inspects a bounded copy of the stock VTIO queue.
Check the last reader and each byte before consuming it through SCF.
A failed copy, ownership mismatch or unexpected byte ends the check.

[TailDeferred](cctseek.inc#L814) requires a quit-byte boundary before discarding deferred
commands. For Q, S, BREAK, d, i, r, leave `dir` for Shell. [CCT_LaunchKeys](cct_os9.asm#L3070)
can check after worker exit even when detach notification failed.

## Test limits

**CoCo 3 · stock EOU · CoCoSDC · Mega Mini MPI** — Playlists, progress,
seek, BREAK, restart and **Q F** passed. No audible slowdown in Browse,
even in large directories.

**GShell** stayed responsive, but playback slowed. GCal would not start
with Calculator open. Playback’s role is unknown.

**Code size** — At 16,304 bytes, `cctplay` has 80 bytes of headroom
before it needs a third 8 KiB block.

**Earlier MAME tests** — CoCoPSG muted on forced exit. Both callbacks
cleared, allocation maps matched baseline and replay succeeded.
Before loop and slice markers, Mega Mini MAME 0.289 delivered 520 OPL2
writes in order in 40.886 s (40.884 s expected). Peak callback time was
2.868 ms over 12 minutes, or 3.329 ms in a separate 21-write mute test.

PAL, 6809 and 512 KiB remain unverified.
