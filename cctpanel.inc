*******************************************************************************
* How much room does this output path have?
*
* User state, outside the audio service. Standard output may be a
* file. On RBF the same function number means disk size. Check the
* path type first. CoWin reports the current working area, which
* may be smaller than the screen. Never change it or read the keyboard.
*
* Entry: none. Return X = usable columns, Y = rows. Reserve the last
* column so the final character cannot wrap or scroll a one-row area.
* Carry set means skip the display, even if playback can continue.
* D and flags scratch. U and DP preserved. The 32 option bytes live
* on the caller's stack only during SS.Opt. This does not establish
* foreground ownership. A background job can share the same window.
*******************************************************************************
CCT_Window
      leas  -(PDSIZE-PD.OPT),S
      leax  ,S
      ldd   #$0100+SS.Opt
      os9   I$GetStt
      bcs   CCT_NoOptions
      lda   PD.DTP-PD.OPT,S
      cmpa  #DT.SCF
      bne   CCT_NoOptions
      leas  PDSIZE-PD.OPT,S
      ldd   #$0100+SS.ScSiz
      os9   I$GetStt
      bcs   CCT_NoWindow
      cmpy  #1
      blo   CCT_NoWindow
      cmpx  #2
      blo   CCT_NoWindow
      leax  -1,X              ; CMPX cleared carry, LEAX preserves it
      rts
CCT_NoOptions
      leas  PDSIZE-PD.OPT,S
CCT_NoWindow
      orcc  #1
      rts

*******************************************************************************
* The compact player runs in user state
*
* CCTOut returns Y=2 when Shell is waiting for this command. The
* player saved the low byte in uiActive. Consume that hint once,
* then use uiActive as a boolean. Require a keyboard
* and a sized output path too. Background launches keep Todd's normal
* output and never poll the keyboard. D/X/Y and flags scratch, U data.
*******************************************************************************
CCT_Interactive
      lda <uiActive
      clr <uiActive
      cmpa #2
      bne PanelOff
      leax uiOptions,U
      ldd #SS.Opt
      os9 I$GetStt
      bcs PanelOff
      lda PD.DTP-PD.OPT,X
      cmpa #DT.SCF
      bne PanelOff
      ldd #SS.KySns
      os9 I$GetStt
      bcs PanelOff
      lbsr CCT_Window
      bcs PanelOff
      inc <uiActive
      inc <uiQuiet
PanelOff
      rts

; CCT has no sample count. A short score reaches $66 before sound
; starts, so let CCT_Duration do the work there. Fourteen 8 KiB blocks
; hold at most 38,229 three-byte writes. Even with chip setup this fits
; the 38,400-record queue. A long rest costs more bytes per record.
; User state, U = player. D/CC scratch. No display work for background.
CCT_BeginDuration
      clra
      clrb
      std <uiTotal
      lda #$FF                 ; no scan unless the tests below enable it
      sta cctResume,U
      tst <uiActive
      beq MeasureReturn
      lda <vgmBlockCount
      cmpa #15
      blo MeasureReturn
      clra
      sta cctResume,U
      std cctFraction,U
      std cctSeconds,U
MeasureReturn
      rts

; Count waits before the loader unmaps a successful read. The sound queue
; may fill minutes before the decoder reaches the end. Skip register
; operands even when they look like waits or $66. For $61 $DF | $02,
; save $DF and take the high byte from the next block (735 samples).
; User state, U = player, Y = bytes read. D/X/Y/CC scratch. No OS calls.
; The caller restores the read result and unmaps on every return.
MeasureLow   equ 3             ; next block starts with both wait bytes
MeasureHigh  equ 4             ; only the high byte is missing
CCT_MeasureBlock
      ldx <mappedBase
      tfr Y,D
      leay D,X
      pshs Y                   ; exclusive end, including a short final read
      ldb cctResume,U
      cmpb #MeasureLow
      lbeq MeasureManual
      lbhi MeasureResume
      abx                      ; skip any remaining write operands
MeasureNext
      cmpx ,S
      bhs MeasureBoundary
      tst <abortFlag
      bne MeasureExit
MeasureFetch
      lda ,X+
      cmpa #$5E
      beq MeasureOPL
      cmpa #$5A
      beq MeasureOPL
      cmpa #$5F
      beq MeasureOPL
      cmpa #$61
      lbeq MeasureManual
      cmpa #$62
      beq Measure735
      cmpa #$63
      beq Measure882
      cmpa #$66
      beq MeasureEnd
      cmpa #$A0
      beq MeasurePSG
      cmpa #$AA
      beq MeasureOPL
      suba #$70
      cmpa #16
      bhs MeasureNext          ; same unknown-byte rule as the chip decoders
      inca
      tfr A,B
      clra
      bra MeasureAdd
MeasurePSG
      ldb <vgmChipType
      cmpb #3
      bne MeasureNext
      bra MeasureWrite
MeasureOPL
      ldb <vgmChipType
      cmpb #3
      beq MeasureNext
; As in CCT_CopyRun, instrument setup often repeats the same opcode.
; Skip two operands at a time, testing the limit before every fetch.
MeasureWrite
      leax 2,X
      cmpx ,S
      bhs MeasureBoundary
      tst <abortFlag
      bne MeasureExit
      cmpa ,X
      bne MeasureFetch
      leax 1,X
      bra MeasureWrite
MeasureBoundary
      tfr X,D
      subd ,S                  ; 0, 1 or 2 bytes into the next block
MeasureSave
      stb cctResume,U
MeasureExit
      puls Y,PC

MeasureEnd
      ldy cctSeconds,U
      ldd cctFraction,U
      beq MeasurePublish
      leay 1,Y                 ; same round up as CCT_Duration
MeasurePublish
      sty <uiTotal
MeasureOff
      ldb #$FF                 ; ignore padding after the first end marker
      bra MeasureSave

Measure735
      ldd #735
      bra MeasureAdd
Measure882
      ldd #882
      bra MeasureAdd
MeasureManual
      ldb #MeasureLow
      cmpx ,S
      bhs MeasureSave
      ldb ,X+
      cmpx ,S
      blo MeasureReadHigh
      stb cctLow,U
      ldb #MeasureHigh
      bra MeasureSave
MeasureResume
      cmpx ,S
      bhs MeasureExit
      ldb cctLow,U
MeasureReadHigh
      lda ,X+
; The display counts 60 player ticks per second. A wait plus the old
; fraction can span two seconds. On carry, subtract the first second
; before comparing the remaining (now 16-bit) sample count.
MeasureUnit equ 60*SamplesPerTick
MeasureAdd
      addd cctFraction,U
      bcs MeasureSecond
MeasureCheck
      cmpd #MeasureUnit
      blo MeasureKeep
MeasureSecond
      subd #MeasureUnit
      ldy cctSeconds,U
      leay 1,Y
      beq MeasureOff           ; outside the display's 16-bit time range
      sty cctSeconds,U
      bra MeasureCheck
MeasureKeep
      std cctFraction,U
      lbra MeasureNext

; Begin one song. Prefer the format's title to the leaf of its path.
; Keep the playlist cursor on the current item until natural completion.
; U = player data, D/X/Y and flags scratch. Folder lookahead may read disk.
CCT_PanelStart
      clr <uiRebuild
      clr <resumeFill
      lda vgmLoopCount,U
      sta <seekLoops
      clr <uiArrow
      clr <uiSeeking
      clra
      clrb
      std <seekBase
      std <uiLastTick
      std <uiFraction
      std <uiSecond
      std <uiNext
      std <uiArtist
; The window belongs to the session. Keep its anchor and any cached
; directory while resetting song counters. The previous frame stays
; visible through loading and queue fill without retaining song data.
      sta <uiIdle
      clr uiPaused,U
      clr seekPart,U
      tst <uiRows
      bne PanelSameView
      sta <uiMode
PanelSameView
      sta <uiProblem
      tst <uiCCT
      bne PanelPath            ; CCT loader or CCT_Duration supplies uiTotal
      lda vgmSongLengthMins,U
      ldb #60
      mul
      addb vgmSongLengthSecs,U
      adca #0
      std <uiTotal
      tst vgmLoopCount,U
      bpl PanelPath
      clr <uiTotal
      clr <uiTotal+1
PanelPath
      lbsr CCT_Folder
      lbsr CCT_FolderNext
      tst <uiCCT
      beq PanelTag
      leax strCCTtitleName,U
      leay strCCTauthorName,U
      bra PanelTitle
PanelTag
      tst gd3TagFlag,U
      beq PanelNext
      leax gd3TagTrackName,U
      leay gd3TagAuthorName,U
PanelTitle
      tst ,X
      beq PanelNext
      stx <uiTitle
      sty <uiArtist
PanelNext
      tst <playlistFlag
      beq PanelStartDone
      ldx <playlistPtr
      ldb #255
PanelFind
      lda ,X+
      cmpa #13
      beq PanelFound
      decb
      bne PanelFind
      bra PanelStartDone
PanelFound
      tst ,X
      beq PanelStartDone
      stx <uiNext
PanelStartDone
      inc <uiDirty
      rts

; Entry A = minimum ready blocks, zero during a full-queue sleep or
; the final drain. After publishing, defer display and directory work
; if the decoder is falling behind. Never wait for a key.
; Status returns X = count:state, Y = score tick from the driver. Decoding
; can run minutes ahead, so songTick is unsuitable for the display.
; Accumulate unsigned differences across 16-bit wraps. At NTSC rates
; 60 ticks approximate one second. Repaint only on seconds or changes.
; U preserved, D/X/Y and flags scratch. Sound errors remain the
; responsibility of CCT_BORROW and CCT_DRAIN.
CCT_Panel
      tst <abortFlag
      lbne PanelReturn
      pshs A
      ldb #CCT_Status
      lda <soundPath
      os9 I$GetStt
      sta <uiClock
      tfr X,D                  ; A = queued blocks, B = state
      bcc PanelReady
      leas 1,S
      rts
PanelReady
      cmpa ,S+
      lblo PanelRefill
      cmpb #CCT_Running
      lbne PanelRefill
      clr <uiRebuild           ; ordinary input and directory work are safe again
      lbsr CCT_NormalPriority
      cmpy #$FFFF
      beq PanelInput
      tfr Y,D
      subd <uiLastTick
      sty <uiLastTick
      addd <uiFraction
PanelSeconds
      cmpd #60
      blo PanelRemainder
      subd #60
      ldx <uiSecond
      leax 1,X
      stx <uiSecond
      inc <uiTick
      bra PanelSeconds
PanelRemainder
      std <uiFraction
; One foreground pass owns any temporary page priority, including
; the directory reads and console write. Restore it even on BREAK,
; a failed read or an idle browser with no playing track.
; U = data, D/X/Y/CC scratch. No driver or Shell priority changes.
PanelInput
      bsr PanelWork
      lbra CCT_NormalPriority
PanelWork
      lbsr CCT_ReadKey
      tst <uiArrow
      beq PanelReadDone
      lbsr CCT_Held
PanelReadDone
      tst <abortFlag
      bne PanelReturn
      lda <uiMode
      cmpa #CCT_BrowseView
      bne PanelPaint
      lbsr CCT_Scan
; Keep the previous page visible until the parent selection is
; known. Q and B can still change views between sector reads.
      tst uiFind,U
      bne PanelReturn
PanelPaint
      lda <uiDirty
      ora <uiTick
      ora <uiMove
      beq PanelReturn
; Borrow the display time for just this frame. Pressing Q or B
; during a preview leaves the real score clock intact.
      tst <uiSeeking
      lbeq CCT_Draw
      ldd <uiSecond
      pshs D
      ldd <uiTarget
      std <uiSecond
      lbsr CCT_Draw
      puls D
      std <uiSecond
PanelReturn
      rts

*******************************************************************************
* Let the listener quit while the queue is still filling
*
* A timed block may hold three seconds of music but only a few
* writes. Reaching twelve blocks can take seconds when the repeat
* crosses an 8 KiB boundary. Keep disk reads and the normal redraw
* behind the reserve. Q and Back only change the view; Stop and
* Finish use the normal cleanup paths. After a seek the same check
* also runs while reconstructing the registers and filling the queue.
* Allow single steps through cached names without scanning the disk or
* using seekImage for another purpose. Leave all other input in order.
*******************************************************************************
; Foreground user state. B = driver state. U preserved, D/X/Y and
; flags scratch. Read at most one command per refill checkpoint.
PanelRefill
      cmpb #CCT_Running
      beq RefillKeys
      cmpb #CCT_Filling
      bne PanelReturn
      tst <uiRebuild
      bne RefillKeys
; A = ready blocks. Only a first block that left the chip silent
; needs help filling the reserve under competing RBF reads. A
; short song or timed slice can start immediately. Raising priority
; there could keep it raised throughout playback below the reserve.
; The first full panel pass or CCT_CANCEL restores normal priority.
      cmpa #1
      bne PanelReturn
      lbra CCT_SeekPriority
RefillKeys
      tst <uiActive
      beq PanelReturn
      bsr PanelFetch
      bcs PanelReturn
      ldb #1
      stb uiDeferred,U
      tst <abortFlag
      bne PanelReturn
      ldb <uiMode
      cmpb #CCT_QuitView
      beq RefillAnswer
      cmpa #'Q
      beq RefillView
      cmpb #CCT_BrowseView
      bne PanelReturn
      tst <uiRebuild
      beq PanelReturn
      tst uiFind,U
      bne PanelReturn
      cmpa #10
      beq RefillDown
      cmpa #12
      bne PanelReturn
      tst <uiChoice
      bne RefillUp
; Up on the first name does nothing. Defer only a real cache
; boundary, where BrowseEarlier would have to reopen the folder.
      ldx <uiBase
      bne PanelReturn
      ldx <uiBase+2
      bne PanelReturn
RefillUp
      clr <uiKey
      lbsr BrowseUp
      bra RefillDraw
RefillDown
      clr <uiKey
      lbsr BrowseDown
RefillDraw
      lbra CCT_Draw
RefillView
      clr <uiKey
      lbsr PanelCommand
      bra RefillDraw
RefillAnswer
      cmpa #'B
      beq RefillView
      cmpa #'S
      beq RefillExit
      cmpa #'F
      bne PanelReturn
RefillExit
      clr <uiKey
      lbsr PanelCommand
      lbra CCT_NormalPriority

; One reader for both paths. Return the command in A with C clear.
; Leave it in uiKey until the caller accepts it. This keeps an arrow
; or Browse command ahead of later keys without starting disk I/O.
; C set means no command or a failed read. D/X/Y scratch, U retained.
PanelFetch
      tst <uiKey
      bne PanelTranslate
PanelReadyKey
      ldd #SS.Ready
      os9 I$GetStt
      bcc PanelHasKey
      tst <abortFlag
      bne PanelNoKey
      clr uiDeferred,U
      clr <uiPending
      bra PanelNoKey
PanelHasKey
      lbsr CCT_KeyByte
      bcc PanelTranslate
PanelNoKey
      clr <uiKey
      orcc #1
      rts
PanelTranslate
      lda <uiKey
      clr <uiPending
      lbsr CONVERT_UPPERCASE
      andcc #$FE
PanelKeyReturn
      rts

CCT_ReadKey
      bsr PanelFetch
      bcs PanelKeyReturn
      tst <abortFlag
      bne PanelKeyReturn
      clr <uiKey
; Dispatch one translated VTIO byte in A. B holds the view after
; case conversion. Test Up/Down in Browse first. Unshifted Left/Right
; belong to playback in both views. Only the remaining Browse keys
; reach CCT_BrowseKey. Space also works while Q is awaiting an answer.
PanelNewKey
      ldb <uiMode
      cmpb #CCT_BrowseView
      bne PanelKey
      cmpa #12
      lbeq BrowseUp
      cmpa #10
      lbeq BrowseDown
PanelKey
      cmpa #32
      lbeq CCT_SpaceKey
      tst uiPaused,U
      bne PanelCommand        ; no held-arrow timer with a stopped clock
; Both views use the same tap and hold logic. Keep arrows out of
; the quit question. VTIO gives shifted arrows their own codes.
      cmpb #CCT_QuitView
      beq PanelCommand
      cmpa #8
      lbeq CCT_Arrow
      cmpa #9
      lbeq CCT_Arrow
PanelCommand
      tst <abortFlag
      lbne PanelIgnore
      clr <uiArrow
      clr <uiSeeking
      inc <uiDirty
      cmpb #CCT_QuitView
      beq PanelAnswer
      cmpa #'Q
      beq PanelAsk
      cmpa #'B
      beq PanelToggle
      tstb
      lbne CCT_BrowseKey
      rts
; User state. B = old view, U = player data. D/X/Y/CC scratch.
; Opening starts a fresh scan. Closing releases the path before the
; player redraw. RBF and CoWin can both block. Preserve the view
; across F$ID and borrow the Shift-page priority for just this pass.
; PanelInput attempts restoration even if CCT_OpenDir fails.
PanelToggle
      pshs B
      lbsr CCT_SeekPriority
      puls B
      tstb
      lbeq CCT_Browse
PanelBack
      lbsr CCT_CloseDir
      clr <uiMode
      rts
PanelAsk
      tst <uiIdle
      bne PanelStop
      stb <uiReturn           ; freeze any directory scan until B
      lda #CCT_QuitView
      sta <uiMode
      rts
PanelAnswer
      cmpa #'B
      bne PanelAction
      lda <uiReturn
      sta <uiMode
      rts
PanelAction
      cmpa #'S
      beq PanelStop
      cmpa #'F
      bne PanelIgnore
; Finish this track only. Keep the owner alive for refills and
; teardown. A finite repeat belongs to this track even when it
; has not reached the queue. Use the same rule as resume from pause.
; The paused decoder applies it again after finding its position.
; During silent reconstruction the decoder may still be several
; loops short of the target. No audible markers exist yet. Finish
; must wait until SeekReady before it disables the next jump.
      ldx <seekLeft
      bne PanelFinish
      tst uiPaused,U
      bne PanelFinish         ; resume finds the paused position before applying F
      tst vgmLoopCount,U
      bpl PanelFinish         ; all finite repeats belong to the track
; Only IRQ knows which pass is audible. Mark its next boundary before
; detaching. A failed request must reach Shell with its actual status.
      lda <soundPath
      ldb #CCT_FinishPass
      os9 I$SetStt
      bcs PanelFinishError
PanelFinish
      tst <abortFlag
      bne PanelIgnore
      clr uiPaused,U          ; F resumes in the owner after Shell returns
      inc <uiFinish
      ldx <seekLeft
      bne FinishHide          ; SeekReady applies the limit at the target
      lbsr CCT_FinishLoops
FinishHide
      lbsr CCT_PanelEnd
      lbra CCT_DetachShell
PanelFinishError
      lbsr CCT_SOUND_ERROR    ; save the first service error and reason
      ; Stop the caller's decoder pass too. CCT_LocalAbort retains
      ; a recorded BREAK through the local stop request below.
PanelStop
      lda #$FF
      lbra CCT_LocalAbort
PanelIgnore
      rts

; Erase only the rows we painted. Release the browser path on
; natural completion, stop, signal and final exit. U preserved.
CCT_PanelEnd
      lbsr CCT_CloseDir
      tst <uiRows
      beq PanelEnded
      lda #CCT_ClearView
      sta <uiMode
      inc <uiDirty
      bsr CCT_Draw
      clr <uiRows
; CoWin has no saved cursor state here. Return Shell to its usual
; visible cursor even if the window size query failed during cleanup.
; Best effort like the frame write. Background jobs never own rows.
      leax CursorOn,PCR
      ldy #2
      lda #STDOUT
CursorRestore
      os9 I$Write
PanelEnded
      rts
CursorOn fdb $0521

*******************************************************************************
* Paint relative to the previous frame, never clear the whole window.
* Each line starts at column zero and reserves the last cell. $09
* moves up, $03 erases this line. Blank excess lines when collapsing.
* One I$Write owns the complete frame. No screen memory or GShell
* window handles belong to cctplay. U preserved, D/X/Y/CC scratch.
*******************************************************************************
CCT_Draw
      lbsr CCT_Window
      lbcs DrawExit
      cmpx #79
      bls DrawWidth
      ldx #79
DrawWidth
      tfr X,D
      cmpb <uiWidth
      beq DrawHeight
      inc <uiDirty
      stb <uiWidth
DrawHeight
      tfr Y,D
      cmpb <uiHeight
      beq DrawFit
      inc <uiDirty
      stb <uiHeight
DrawFit
      cmpb <uiRows
      bhs DrawReady
      clr <uiRows
DrawReady
      leay uiFrame,U
      ldb <uiRows
      bne DrawExisting
      ldd #$0520              ; hide CoWin cursor with the first frame
      std ,Y++
      bra DrawTop
DrawExisting
      tst <uiDirty
      bne DrawFull
      tst <uiMove
      beq DrawClock
      lbsr CCT_MoveMark
      lbcc DrawWrite
      ldb <uiRows             ; tiny view, overwrite in place
      bra DrawFull
DrawClock
      clr <uiTick
      lbra CCT_Refresh
DrawFull
      decb
      beq DrawTop
DrawUp
      lda #9
      sta ,Y+
      decb
      bne DrawUp
DrawTop
      clr <uiMove
      clr <uiTick
      clr <uiDirty
      clr <uiLine
      lbsr CCT_Line
      lda <uiMode
      beq DrawPlayer
      cmpa #CCT_ClearView
      beq DrawSend
      cmpa #CCT_BrowseView
      bne DrawQuit
      lbsr CCT_DrawList
      bra DrawSend
DrawQuit
      tst uiPaused,U
      beq DrawQuestion
      lbsr PauseLabel
      lda <uiCols
      cmpa #24
      bhs DrawQuestion
      leax AskTiny,PCR
      bra DrawPrompt
DrawQuestion
      leax AskLong,PCR
      lda <uiWidth
      cmpa #24
      bhs DrawPrompt
      leax AskShort,PCR
      cmpa #19
      bhs DrawPrompt
      leax AskTiny,PCR
DrawPrompt
      lbsr CCT_Text
      bra DrawSend
DrawPlayer
      tst <uiIdle
      beq DrawSong
      leax IdleKeys,PCR
      lbsr CCT_Text
      bra DrawTail
DrawSong
      lbsr CCT_Now
DrawTail
      lbsr CCT_EndRow
DrawSend
      lda <uiLine
      ldb <uiRows
      sta <uiRows
      subb <uiRows
      bls DrawWrite
      pshs B
DrawBlank
      lda #10
      sta ,Y+
      ldx #$0D03
      stx ,Y++
      decb
      bne DrawBlank
      puls B
DrawReturn
      lda #9
      sta ,Y+
      decb
      bne DrawReturn
DrawWrite
      leax uiFrame,U
      pshs X
      tfr Y,D
      subd ,S++
      tfr D,Y
      lda #STDOUT
      os9 I$Write
DrawExit
      rts

; A clock tick leaves the layout intact. Overwrite fixed fields in
; place without erasing text or the directory. Enter in user state
; with B = rows, Y = empty frame and U = player data. D/X/Y/CC
; scratch. Return to the bottom row for the next relative redraw.
; Like a full frame, one best-effort I$Write can block in CoWin.
CCT_Refresh
      lda <uiMode
      cmpa #CCT_QuitView
      bhs DrawExit            ; quit question has no clock
      lda <uiWidth
      sta <uiCols
      cmpb #1
      bne RefreshRows
      tst <uiMode
      bne DrawExit            ; tiny Browse shows only the selection
      lda #13
      sta ,Y+
      lbsr NowSmall
      bra DrawWrite
RefreshRows
      subb #2                 ; row two contains the clock in both views
      pshs B
RefreshUp
      lda #9
      sta ,Y+
      decb
      bne RefreshUp
      lda #13
      sta ,Y+
      tst <uiMode
      bne RefreshList
      lbsr CCT_Progress
      bra RefreshReturn
RefreshList
      ldd <uiSecond
      lbsr CCT_Time
      lda <uiRows
      cmpa #4                 ; in three rows the footer occupies row three
      blo RefreshReturn
      ldd <uiTotal
      beq RefreshReturn
      ldd #$0A0D
      std ,Y++
      dec ,S
      lda <uiLeft
      sta <uiCols
      sta <uiBar
      lbsr CCT_Bar
RefreshReturn
      puls B
      lda #10
RefreshDown
      sta ,Y+
      decb
      bne RefreshDown
      lbra DrawWrite

; Finish a main player row without sending a space for every
; unused column. CoWin and CoVDG $04 clear from here to the end,
; just as in ListMore. No cursor movement needed before LF/CR.
; User state. Y advances by at most one byte. A/CC scratch.
; Leave a full row alone. Preserve B/X/U and the remaining count.
CCT_EndRow
      tst <uiCols
      beq RowDone
      lda #4
      sta ,Y+
RowDone
      rts

; Y advances through the frame. X points to a terminated string.
; Only printable ASCII reaches CoWin. uiCols limits every field.
CCT_Line
      tst <uiLine
      beq LineFirst
      tst <uiMode
      bne LineBreak
      bsr CCT_EndRow
LineBreak
      lda #10
      sta ,Y+
LineFirst
; Overwrite each row from column zero. Erase any old suffix only
; after writing the new text so the title never goes blank.
; User state, U preserved. Y advances, uiCols resets, D/CC scratch.
      lda #13
      sta ,Y+
      lda <uiMode
      cmpa #CCT_BrowseView
      bls LineReady
      lda #3
      sta ,Y+
LineReady
      inc <uiLine
      lda <uiWidth
      sta <uiCols
      rts
CCT_Text
      lda ,X+
      cmpa #32
      blo TextDone
      cmpa #127
      blo TextChar
      lda #'?
TextChar
      bsr CCT_Char
      tst <uiCols
      bne CCT_Text
TextDone
      rts
CCT_Space
      lda #32
CCT_Char
      tst <uiCols
      beq TextDone
      dec <uiCols
      sta ,Y+
      rts

; Render a duration in D as MM:SS. Saturate unusually long display
; values at 99:59, without changing the queue or loop deadlines.
CCT_Time
      cmpd #5999
      bls TimeStart
      ldd #5999
TimeStart
      ldx #0
TimeMinute
      cmpd #60
      blo TimeSeconds
      subd #60
      leax 1,X
      bra TimeMinute
TimeSeconds
      pshs B
      tfr X,D
      bsr CCT_Pair
      lda #':
      bsr CCT_Char
      puls B
CCT_Pair
      lda #'0
PairTen
      cmpb #10
      blo PairOnes
      subb #10
      inca
      bra PairTen
PairOnes
      bsr CCT_Char
      tfr B,A
      adda #'0
      bra CCT_Char

; A late poll can skip the whole last second. Only a natural end
; may finish a visible bar in that case. Never paint on stop, switch,
; detached playback or unknown duration. User state, U preserved,
; D/X/Y/flags scratch. One best-effort write, no extra sleep.
CCT_CompleteBar
      tst <uiRows
      beq CompleteReturn
      ldd <uiTotal
      beq CompleteReturn
      subd #1
      cmpd <uiSecond
      bls CompleteReturn
      ldd <uiTotal
      std <uiSecond
      lbra CCT_Draw
CompleteReturn
      rts

; A bar cell represents total / width seconds. Repeated addition
; retains fractions without a multiply overflow. D/X scratch.
CCT_Bar
      ldd <uiTotal
      beq BarExit
; The final whole-second update may be the last frame before
; CCT_Done. For 00:24, fill every cell at 00:23, even on a wide
; display. Leave the clock and all audio deadlines unchanged.
; User state. U preserved, Y advances by uiBar cells, D/CC scratch.
      subd #1
      cmpd <uiSecond
      bhi BarMeasure
      ldb <uiBar
      beq BarExit
      stb <uiUsed
      bra BarPrint
BarMeasure
      clr <uiBarRest
      clr <uiBarRest+1
      clr <uiUsed
      ldb <uiBar
      beq BarExit
BarCell
      pshs B
      ldd <uiSecond
      addd <uiBarRest
      cmpd <uiTotal
      blo BarDash
      subd <uiTotal
      inc <uiUsed
BarDash
      std <uiBarRest
      puls B
      decb
      bne BarCell
      ldb <uiBar
BarPrint
      lda #45
      tst <uiUsed
      beq BarSend
      dec <uiUsed
      lda #61
BarSend
      lbsr CCT_Char
      decb
      bne BarPrint
BarExit
      rts

; Use three or four rows when possible. Keep a one-row fallback.
; Y advances through the frame. All choices use working dimensions.
CCT_Now
      tst uiPaused,U
      beq NowActive
      lbsr PauseLabel
      ldx <uiTitle
      lbsr CCT_Text
      lda <uiHeight
      cmpa #3
      lblo NowDone
      lda <uiWidth
      cmpa #21
      lblo NowDone
      lbsr CCT_Line
      lbra CCT_Progress
NowActive
      lda <uiHeight
      cmpa #3
      lblo NowSmall
      lda <uiWidth
      cmpa #21
      lblo NowSmall
      suba #7
      sta <uiCols
      ldx <uiTitle
      lbsr CCT_Text
      ldx <uiArtist
      beq NowHint
      tst ,X
      beq NowHint
      lda <uiCols
      cmpa #8
      blo NowHint
      lbsr CCT_Space
      lda #'/
      lbsr CCT_Char
      lbsr CCT_Space
      lbsr CCT_Text
NowHint
      lda <uiCols
      adda #7
      sta <uiCols
      cmpa #23
      blo NowBrowse
      lbsr CCT_Space
      leax Opl3Name,PCR
      lda <vgmChipType
      cmpa #1
      beq NowChip
      leax Opl2Name,PCR
      cmpa #2
      beq NowChip
      leax PsgName,PCR
      cmpa #'G
      bne NowChip
      leax GmcName,PCR
NowChip
      lbsr CCT_Text
NowBrowse
      leax KeyHint,PCR
      lda <uiCols
      cmpa #16
      bhs NowKeys
      leax TinyHint,PCR
NowKeys
      lbsr CCT_Text
      lbsr CCT_Line
      lbsr CCT_Progress
      lbsr CCT_Line
      leax FolderLabel,PCR
      lbsr CCT_Text
      leax uiFolder,U
      lbsr CCT_Text
      ldx <uiNext
      beq NowDone
      lda <uiCols
      cmpa #18
      bhs NowInline
      lda <uiHeight
      cmpa #4
      blo NowDone
      lbsr CCT_Line
      bra CCT_NextName
NowInline
      lbsr CCT_Space
; Append a real next filename, without repeating a long directory.
; X walks one CR-terminated path. U preserved, D/X/CC scratch.
CCT_NextName
      ldx <uiNext
      beq NowDone
      leax NextLabel,PCR
      lbsr CCT_Text
      ldx <uiNext
      pshs X
NextLeaf
      lda ,X+
      cmpa #32
      bls NextFound
      cmpa #'/
      bne NextLeaf
      stx ,S
      bra NextLeaf
NextFound
      puls X
      lbra CCT_Text
NowDone
      rts
; Append the fixed-width player progress row to Y, bounded by uiCols.
; User state, U preserved, D/X/CC scratch. Unknown lengths omit the bar.
CCT_Progress
      lda <uiWidth
      suba #12
      sta <uiBar
      lbsr CCT_Bar
      ldd <uiTotal
      bne NowElapsed
      leax Elapsed,PCR
      lbsr CCT_Text
NowElapsed
      lbsr CCT_Space
      ldd <uiSecond
      lbsr CCT_Time
      ldd <uiTotal
      beq ProgressDone
      lda #'/
      lbsr CCT_Char
      ldd <uiTotal
      lbsr CCT_Time
ProgressDone
      rts
NowSmall
      lda <uiWidth
      cmpa #10
      blo NowClock
      lsra
      sta <uiCols
      ldx <uiTitle
      lbsr CCT_Text
      lda <uiWidth
      lsra
      adca <uiCols
      sta <uiCols
      lbsr CCT_Space
      lda <uiCols
      suba #6
      bls NowClock
      sta <uiBar
      lbsr CCT_Bar
      lbsr CCT_Space
NowClock
      ldd <uiSecond
      lbra CCT_Time

PauseLabel
      leax PausedText,PCR
      lbra CCT_Text
PausedText  fcn "Paused "
AskLong     fcn "S Stop  F Finish  B Back"
AskShort    fcn "B Back S Stop F Fin"
AskTiny     fcn "B/S/F"
IdleKeys    fcn "B Browse  Q Quit"
Opl3Name    fcn "OPL3"
Opl2Name    fcn "OPL2"
PsgName     fcn "PSG"
GmcName     fcn "GMC"
KeyHint     fcn " B Browse Q Quit"
TinyHint    fcn " B/Q"
Elapsed     fcn "Elapsed"
FolderLabel fcn "Folder: "
NextLabel   fcn "Next: "
