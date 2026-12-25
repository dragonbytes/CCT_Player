*******************************************************************************
* Browse without changing either working directory
*
* uiFolder is the current song's folder. uiLocation is the browser's
* independent path. Both end in CR for I$Open. No I$ChgDir, Shell,
* extra process or new window. uiPlaying survives a change of track.
* All these routines run in the player, with U = data. D/X/Y and
* flags are scratch unless specified. No directory access from IRQ.
*******************************************************************************
; Find the last slash in the original song path, then build its
; folder separately. Keep filenamePtr and the leaf in uiTitle intact.
; In OS-9 "." means this directory, ".." its parent, "..." two
; parents, and so on. Resolve them before Browse starts trimming
; components. U = data, D/X/Y and flags scratch. No disk calls.
CCT_Folder
      ldx <filenamePtr
      stx <uiTitle
      ldb #CCT_PathMax
FolderScan
      lda ,X+
      cmpa #32
      bls FolderStart
      cmpa #'/
      bne FolderMore
      stx <uiTitle
FolderMore
      decb
      bne FolderScan

; Build with a trailing slash. The word on the stack is the floor
; below which a parent cannot remove an ordinary name. On an absolute
; path it protects the device; on a relative path it protects any
; unresolved parent references. uiFolderRoot is zero, positive for
; relative parents, or negative for an absolute device.
; Every copied component already has a slash in the source. Removing
; a name shortens the result; a retained dot prefix uses no more bytes
; than its original references. The output fits the same 255 bytes.
FolderStart
      ldx <filenamePtr
      leay uiFolder,U
      pshs Y
      clr <uiFolderRoot
      lda ,X
      cmpa #'/
      bne FolderNext
      dec <uiFolderRoot
      sta ,Y+
      leax 1,X
      cmpx <uiTitle
      beq FolderEnd
FolderDevice
      lda ,X+
      sta ,Y+
      cmpa #'/
      bne FolderDevice
      sty ,S
FolderNext
      cmpx <uiTitle
      beq FolderEnd
      lda ,X
      cmpa #'.
      bne FolderName
      pshs X
      clrb
FolderDots
      lda ,X+
      cmpa #'.
      bne FolderDotEnd
      incb
      bra FolderDots
FolderDotEnd
      cmpa #'/
      beq FolderResolve
      puls X                  ; a name such as .music, not a dot reference
FolderName
      lda ,X+
      sta ,Y+
      cmpa #'/
      bne FolderName
      bra FolderNext

FolderResolve
      leas 2,S
      decb                    ; one dot stays here; each extra dot goes up
      beq FolderNext
FolderUp
      cmpy ,S
      beq FolderFloor
      leay -1,Y               ; skip trailing slash
FolderBack
      cmpy ,S
      beq FolderPopped
      lda ,-Y
      cmpa #'/
      bne FolderBack
      leay 1,Y
      bra FolderPopped
FolderFloor
      lda <uiFolderRoot
      bmi FolderNext          ; RBF cannot climb above the device root
      beq FolderFirstDot
      leay -1,Y               ; extend the unresolved relative dot prefix
      bra FolderAddDot
FolderFirstDot
      inc <uiFolderRoot
      lda #'.
      sta ,Y+
FolderAddDot
      lda #'.
      sta ,Y+
      lda #'/
      sta ,Y+
      sty ,S
FolderPopped
      decb
      bne FolderUp
      bra FolderNext

FolderEnd
      leas 2,S
      leax uiFolder,U
      pshs X
      cmpy ,S++
      bne FolderTrim
      lda #'.
      sta ,Y+
      bra FolderCR
FolderTrim
      leay -1,Y               ; replace the temporary slash with CR
FolderCR
      lda #13
      sta ,Y
      rts

; X and Y point to two 255-byte local path buffers. Advance both
; through CR. Only paths already bounded by Folder or Join arrive here.
CCT_PathCopy
      lda ,X+
      sta ,Y+
      cmpa #13
      bne CCT_PathCopy
      rts

; B from the player starts in the song folder. Copy the path because
; Enter may descend elsewhere while this song keeps playing. Return
; carry from CCT_OpenDir. PanelWork draws uiProblem on an open error.
CCT_Browse
      lbsr ForgetParent
      lda #CCT_BrowseView
      sta <uiMode
      leax uiFolder,U
      leay uiLocation,U
      bsr CCT_PathCopy
; Fresh listings and endpoint jumps forget the old highlight.
; ParentSet calls CCT_OpenDir separately to retain its search target.
BrowseFirst
      clr uiRemember,U
      lbra CCT_OpenDir

; PanelNewKey already handled Up/Down and the playback controls.
; Here Enter opens the selection. Shift-Left/Right jump to the ends
; and Shift-Up/Down move by the number of visible names.
CCT_BrowseKey
; Under competing disk reads even a cached page can spend most of
; its time waiting to run. Borrow the seek priority for this pass
; only. A = VTIO key, U = data. The seek scratch is free here.
; Only the four Shift keys qualify ($1B is Escape). D/X/Y/CC
; scratch. PanelInput restores our own priority after the write.
; Other priorities and failed requests keep normal scheduling.
      cmpa #$18
      blo BrowseDispatch
      cmpa #$1C
      bhi BrowseDispatch
      cmpa #$1B
      beq BrowseDispatch
      pshs A
      lbsr CCT_SeekPriority
      puls A
BrowseDispatch
      cmpa #$18
      lbeq BrowseTop
      cmpa #$19
      lbeq BrowseLast
      tst <uiBack
      bne BrowseDone
      tst <uiCount
      beq BrowseDone
      cmpa #$1C
      lbeq BrowsePageUp
      cmpa #$1A
      lbeq BrowsePageDown
      cmpa #13
      bne BrowseDone
      ldb <uiChoice
      lbsr CCT_Name
      ldb ,X
      cmpb #2
      lbeq CCT_Parent
      tstb
      lbeq CCT_Select
BrowseFolder
      lbsr CCT_Join
      lbcs BrowseProblem
BrowseEnter
      lbsr RememberParent
      leax uiCandidate,U
      leay uiLocation,U
      lbsr CCT_PathCopy
      clr uiRemember,U
      lbra CCT_OpenDir
BrowseUp
      tst <uiBack
      bne BrowseDone
      tst <uiChoice
      lbeq BrowseEarlier
      lda <uiChoice
      deca
      bra BrowseMove
BrowseDown
      lda <uiChoice
      inca
      cmpa <uiCount
      bhs BrowseDone
BrowseMove
      ldb <uiChoice
      incb
      stb <uiMove
      lbra BrowseChoose
BrowseDone
      rts

; Trim one component, remembering it so the parent listing can
; select the directory we just left. Stop at an absolute device
; name. Relative paths may climb with OS-9's ".." notation.
CCT_Parent
      leax uiLocation,U
      leay ,X
ParentFind
      lda ,X+
      cmpa #13
      beq ParentFound
      cmpa #'/
      bne ParentFind
      leay ,X
      bra ParentFind
ParentFound
      leax uiLocation,U
      pshs X
      cmpy ,S++
      beq ParentRelative
      leax -1,Y
      leay uiLocation,U
      pshs Y
      cmpx ,S++
      lbeq BrowseDone
      bra ParentTrim
ParentRelative
      lda ,X
      cmpa #'.
      bne ParentTrim
      lda 1,X
      cmpa #13
      beq ParentDots
      cmpa #'.
      bne ParentTrim
ParentDots
      leax 1,X
ParentDotLoop
      lda ,X+
      cmpa #13
      bne ParentDotLoop
      leay uiLocation+CCT_PathMax,U
      pshs Y
      cmpx ,S++
      lbhi BrowseProblem
      lda #'.
      sta -1,X
      lda #13
      sta ,X
      clr uiRemember,U
      lbra CCT_OpenDir
ParentTrim
      pshs X
      lda ,X
      cmpa #'/
      bne ParentSave
      leax 1,X
ParentSave
      leay uiRemember,U
      ldb #29
ParentByte
      lda ,X+
      cmpa #13
      beq ParentSaved
      sta ,Y+
      decb
      bne ParentByte
ParentSaved
      clr ,Y
      puls X
      leay uiLocation,U
      pshs Y
      cmpx ,S++
      bne ParentSet
      lda #'.
      sta ,X+
ParentSet
      lda #13
      sta ,X
      bsr CCT_OpenDir
      bcs ParentDone
      lbra SeekParent
ParentDone
      rts

; User state. U = player data, uiLocation ends in CR. D/X/Y scratch.
; A folder change discards both the old path and its byte offset.
; I$Open can block. On error set carry and uiProblem, leaving uiDir
; closed. On success the next panel pass can read from this path.
CCT_OpenDir
      lbsr CCT_CloseDir
      clra
      clrb
      std <uiBase
      std <uiBase+2
; Reuse our open path for jumps in the same folder. At EOF
; ScanClose already released it, so open again in that case.
BrowseReset
      clr <uiDirEOF
      clr uiFind,U
      clr <uiBack
      clr <uiBottom
      clr <uiMove
      clr <uiChoice
      clr <uiTop
      clr <uiCount
      clr <uiProblem
      lda <uiDir
      bpl DirReady
      leax uiLocation,U
      lda #DIR.+READ.
      os9 I$Open
      bcs BrowseProblem
      sta <uiDir
DirReady
      andcc #$FE
      rts
BrowseProblem
      lda #1
      sta <uiProblem
      orcc #1
      rts
; User state. EOF, B and final teardown may all reach this routine.
; Retire the path number after one close attempt, even on error.
; A stale number could later refer to a song. Cached names survive
; until BrowseReset. D and flags scratch. Preserve X/Y/U.
CCT_CloseDir
      lda <uiDir
      bmi DirClosed
      os9 I$Close
      lda #$FF
      sta <uiDir
DirClosed
      rts

; B = index (0..95). X returns the 32-byte cache record. Byte zero
; is 0 for file, 1 for directory, 2 for parent. Name follows in ASCII.
CCT_Name
      lda #32
      mul
      leax uiNames,U
      leax D,X
      rts

*******************************************************************************
* Read the first screen together. Five names plus a spare let Down
* move immediately. The two dot records make seven reads at most.
* Refill a page in the same bounded batches. With a full screen
* read one spare or continue the search for the folder we left.
* Keep the path until EOF, a view change or final cleanup.
*
* User state, U = data, D/X/Y/CC scratch. No disk calls from IRQ.
* SS.FDInf looks up the attribute byte by the entry's 24-bit sector.
* A failed read closes this path without stopping the song.
*******************************************************************************
CCT_Scan
      tst <uiDir
      bmi ScanReturn
      tst uiFind,U
      lbne CCT_FindParent
      tst <uiBack
      lbne BrowseReverse
      lda <uiCount
      beq ScanFirst
      suba <uiTop
      cmpa #5
      blo ScanFirst
      lda <uiCount
      cmpa #6
      blo ScanOne
      tst uiRemember,U
      bne ScanOne
      suba <uiChoice
      cmpa #2
      blo ScanOne
ScanReturn
      rts
ScanFirst
      ldb #7
ScanBatch
      pshs B
      bsr ScanOne
      puls B
      tst <uiDir
      bmi ScanReturn
      tst <abortFlag
      bne ScanReturn
      decb
      bne ScanBatch
      rts
ScanOne
      lda <uiCount
      cmpa #96
      bne ScanRead
      lbsr BrowseShift
      tst <uiDir
      bmi ScanReturn
ScanRead
      lda <uiDir
      leax uiEntry,U
      ldy #DIR.SZ
      os9 I$Read
      lbcs ScanEnd
      cmpy #DIR.SZ
      lbne ScanBad
      lda ,X
      beq ScanReturn
      cmpa #$AE
      beq ScanReturn
; RBF may read a separate sector for every SS.FDInf. Leave
; the directory sector in place for familiar music names. Enter
; still checks the file and can open a folder with a music suffix.
      clr uiAttr,U
; The RBF parent record is always a directory. ScanName assigns
; its special type directly. Avoid reading its descriptor on B.
      ldd ,X
      cmpd #$2EAE
      beq ScanFile
      lbsr BrowseMusicName
      bcs ScanFile
      lda DIR.FD,X
      ldb #1
      tfr D,Y
      lda <uiDir
      ldb #SS.FDInf
      pshs U
      leax uiAttr,U
      ldu uiEntry+DIR.FD+1,U
      os9 I$GetStt
      puls U
      lbcs ScanBad
ScanFile
      ldb <uiCount
      lbsr CCT_Name
      tfr X,Y
      clr ,Y
      tst uiAttr,U
      bpl ScanName
      inc ,Y
ScanName
      leax uiEntry,U
      ldd ,X
      cmpd #$2EAE             ; ".." with the RBF end bit
      bne ScanCopy
      lda #2
      sta ,Y
ScanCopy
      leay 1,Y
      lbsr CCT_Leaf
      leay uiRemember,U
ScanMatch
      lbsr CCT_NameMatch
      bne ScanAdd
      lda <uiCount
      sta <uiChoice
      clr uiRemember,U
      inc <uiDirty
ScanAdd
      tst <uiBottom
      beq ScanCount
      lda <uiCount
      sta <uiChoice
      dec <uiBottom
ScanCount
      inc <uiCount
      lda <uiCount
      cmpa #48
      bne ScanPaint
      lbsr BrowseMiddle
      lda <uiCount
ScanPaint
      suba <uiTop
      cmpa #6
      bhs DirQuiet
      inc <uiDirty
DirQuiet
      rts
ScanEnd
      cmpb #E$EOF
      bne ScanBad
      inc <uiDirEOF           ; a closed path alone could mean a read error
      bra ScanClose
ScanBad
      clr uiFind,U
      lbsr BrowseProblem
ScanClose
      inc <uiDirty
      lbra CCT_CloseDir

; User state. X points to a raw RBF name. Only the last byte
; has bit 7 set. Inspect at most 29 bytes before the sector
; number. Carry set for .VGM or .CCT (either case). D and
; flags scratch. Preserve X, Y and U. No path or disk calls.
BrowseMusicName
      pshs X
      ldb #29
MusicEnd
      tst ,X+
      bmi MusicSuffix
      decb
      bne MusicEnd
MusicOther
      andcc #$FE
      puls X,PC
MusicSuffix
      cmpb #26
      bhi MusicOther
      lda -4,X
      cmpa #'.
      bne MusicOther
      ldd -3,X
      anda #$DF
      andb #$DF
      cmpd #$5647             ; VG
      bne MusicCCT
      lda -1,X
      anda #$5F
      cmpa #'M
      bra MusicCheck
MusicCCT
      cmpd #$4343             ; CC
      bne MusicOther
      lda -1,X
      anda #$5F
      cmpa #'T
MusicCheck
      bne MusicOther
      orcc #1
      puls X,PC

; Match two NUL-terminated RBF names in user state. A/X/Y and
; flags scratch, B and U preserved. Z = equal.
; RBF clears ASCII bit 5 ($DF) when comparing names. Test both
; terminators separately so a matching prefix is not a name match.
; Do not change the remembered name or the spelling in the list.
CCT_NameMatch
      lda ,X+
      beq NameMatchEnd
      tst ,Y
      beq NameMatchShort
      eora ,Y+
      anda #$DF
      beq CCT_NameMatch
      rts
NameMatchShort
      tsta                    ; X still has a name byte, so Z is clear
      rts
NameMatchEnd
      tst ,Y+
      rts

; Copy one RBF leaf from X to Y, returning X at the ASCII name.
CCT_Leaf
      pshs Y
      ldb #29
ScanByte
      lda ,X+
      anda #$7F
      sta ,Y+
      tst -1,X
      bmi ScanSaved
      decb
      bne ScanByte
ScanSaved
      clr ,Y
      puls X
      rts

; X = record. Join the browser path and leaf in uiCandidate.
; Reject overlong paths instead of opening a different, truncated one.
; Return carry set on overflow. D/X/Y scratch, U preserved.
CCT_Join
      leax 1,X
      leay uiLocation,U
; X = ASCII leaf, Y = CR-terminated folder. Both views use the same limit.
JoinPath
      pshs X
      tfr Y,X
      leay uiCandidate,U
      lbsr CCT_PathCopy
      lda #'/
      sta -1,Y
      leax uiCandidate+CCT_PathMax,U
      tfr X,D
      puls X
      pshs D
JoinMore
      lda ,X+
      beq JoinEnd
      cmpy ,S
      bhs JoinLong
      sta ,Y+
      bra JoinMore
JoinEnd
      lda #13
      sta ,Y
      andcc #$FE
      leas 2,S
      rts
JoinLong
      orcc #1
      leas 2,S
      rts

*******************************************************************************
* One song ahead, independent of the Browse cursor
*
* Enter checks a candidate before it interrupts a playing song. The
* same short probe lets a folder skip unreadable or unrelated files.
* User state, U = player data. D/X/Y scratch. Carry set on rejection.
* Close the temporary path even on a short read. The loader still
* checks the complete file and chip support when the song starts.
*******************************************************************************
CCT_Probe
      leax uiCandidate,U
ProbePath
      lda #READ.
      os9 I$Open
      bcs SelectBad
      pshs A
      bsr ProbeFile
      puls A
      pshs CC,B               ; preserve the probe result across Close
      os9 I$Close
      puls CC,B,PC
ProbeFile
      leax vgmDataBuffer,U
      ldy #256                ; same header buffer and read size as VGM_OPEN_FILE
      os9 I$Read
      bcs SelectBad
; A short playlist can fit in fewer bytes than a CCT header.
; Carry set with B = 1 lets only Enter open it. Folder lookahead
; skips playlists, so it cannot unexpectedly start a second list.
      lbsr CCT_IsPlaylist
      bne ProbeSong
      ldb #1
      orcc #1
      rts
ProbeSong
      cmpy #4                 ; compare only a complete signature
      blo SelectBad
      pshs A                  ; retain the open path for SS.Size
      ldd ,X
      cmpd #$5667
      bne SelectCCT
      ldd 2,X
      cmpd #$6D20
      bne SelectCCT
      puls A
      ; Validate offsets and clocks while the current song still owns
      ; sound. Only an actual playlist may return B = 1 with carry set.
      lbsr CCT_CheckVGM
      bcs SelectBad
      cmpa #2                 ; OPL3 or OPL2, as for CCT below
      bhi ProbeGood
      bra ProbeOPL
SelectCCT
      puls A
      lbsr CCT_CheckHeader
      bcs SelectBad
      cmpb #3
      beq ProbeGood
ProbeOPL
      tst <oplDetectFlag      ; keep the playing song if OPL is absent
      beq SelectBad
ProbeGood
      andcc #$FE
      rts
SelectBad
      clrb
      orcc #1
      rts

*******************************************************************************
* Main player arrows. User state, U = data. D/X/Y and flags scratch.
* Do no disk I/O here. The producer may still have a queue block
* mapped. Request the same stop as Enter, then let CCT_Switch open
* the chosen song only after the driver and mappings are quiet.
*
* A command-line file has no neighbours. An M3U is a packed list
* of CR-terminated paths. Skip the CR just before the current path,
* then walk back to the previous separator or the buffer boundary.
* Neither direction wraps or restarts the song at an endpoint.
*******************************************************************************
CCT_Previous
      tst <uiIdle
      bne ArrowDone
      tst <playlistFlag
      beq ArrowFolder
      ldx <playlistPtr
      leay playlistBuffer,U
      pshs Y
      cmpx ,S
      beq ArrowFirst
      leax -1,X
ArrowBack
      cmpx ,S
      beq ArrowFound
      lda -1,X
      cmpa #13
      beq ArrowFound
      leax -1,X
      bra ArrowBack
ArrowFound
      leas 2,S
; PRINT_LOADING_MSG increments the track number on every load.
; Backing up two before loading makes track 3 become track 2.
      dec <playlistCurTrack
      dec <playlistCurTrack
      bra ArrowList
ArrowFirst
      leas 2,S
ArrowDone
      rts
ArrowFolder
      leax uiPlaying,U
      cmpx <filenamePtr
      bne ArrowDone
      leax FolderPrevious,U
      tst ,X
      beq ArrowDone
      bra ChangePath
CCT_NextSong
      tst <uiIdle
      bne ArrowDone
      ldx <uiNext
      beq ArrowDone
      tst <playlistFlag
      beq ChangePath
ArrowList
      stx <playlistPtr
      bra ChangeSong

; X = selected row. Enter on a song leaves any M3U for folder playback.
CCT_Select
      lbsr CCT_Join
      lbcs BrowseProblem
      lbsr CCT_Probe
      bcc SelectSong
      tstb
      lbne CCT_SelectList
; A music suffix only affects the displayed brackets. Verify
; a possible directory before changing uiLocation. Close this
; temporary probe even if the normal reopen will fail.
      leax uiCandidate,U
      lda #DIR.+READ.
      os9 I$Open
      lbcs BrowseProblem
      os9 I$Close
      lbra BrowseEnter
SelectSong
      leax uiCandidate,U
ChangePath
      clr <playlistFlag
      clr <playlistCurTrack
      leay uiPlaying,U
      lbsr CCT_PathCopy
ChangeSong
      tst <abortFlag
      bne ArrowDone
      inc <uiChange
      lda #$FF
      lbra CCT_LocalAbort
*******************************************************************************
* Find both neighbours before starting the clock, never in a refill or
* interrupt. U = player data, D/X/Y/CC scratch. Only Browse loads
* from uiPlaying. Its switch has retired the M3U, so playlistBuffer
* can hold the next CR-terminated path without another allocation.
*
* Walk a private RBF path in display order. Match the current leaf
* before looking ahead. The user can leave Browse or change folders
* without moving this position. No match, EOF or error leaves uiNext
* zero. Close our directory before returning, even after BREAK.
*******************************************************************************
FolderPrevious equ playlistBuffer+CCT_PathMax+1
CCT_FolderNext
      leax uiPlaying,U
      cmpx <filenamePtr
      bne NextReturn
      clr FolderPrevious,U
      leax uiFolder,U
      lda #DIR.+READ.
      os9 I$Open
      bcs NextReturn
      pshs A
      clrb
      pshs B                    ; nonzero after matching this song
NextRecord
      tst <abortFlag
      bne NextClose
      lda 1,S
      leax uiEntry,U
      ldy #DIR.SZ
      os9 I$Read
      bcs NextClose
      cmpy #DIR.SZ
      bne NextClose
      tst ,X
      beq NextRecord            ; deleted slot
      leay playlistBuffer,U
      lbsr CCT_Leaf
      tst ,S
      bne NextTry
      ldy <uiTitle             ; leaf pointer before applying tags
NextMatch
      lda ,X+
      beq NextEnd
      cmpa ,Y+
      bne NextRecord
      bra NextMatch
NextEnd
      lda ,Y
      cmpa #13
      bne NextRecord
      lda 1,S
      lbsr CCT_FindPrevious
      bcs NextClose
      inc ,S
      bra NextRecord
NextTry
      bsr CCT_TryLeaf
      bcs NextRecord
      leax uiCandidate,U
      leay playlistBuffer,U
      sty <uiNext
      lbsr CCT_PathCopy
NextClose
      leas 1,S
      puls A
      os9 I$Close
NextReturn
      rts

; X = leaf. Both directions skip the same unreadable or non-song
; entries. Carry clear leaves the checked path in uiCandidate.
CCT_TryLeaf
      leay uiFolder,U
      lbsr JoinPath
      bcs TryReturn
      lbra CCT_Probe
TryReturn
      rts

*******************************************************************************
* A = our private directory path, U = data. Run before playback in
* user state. D/X/Y and flags scratch. Leave U and the forward scan
* position intact. Carry set if the forward position cannot be restored.
*
* Opening every earlier file to find one neighbour is slow on disk.
* SS.Pos gives X:U just after this 32-byte RBF entry. Back up two
* records for the preceding name. Repeat only for rejected entries.
* Save the checked path in a second 255-byte slot of the retired M3U.
*******************************************************************************
CCT_FindPrevious
      pshs A
      ldb #SS.Pos
      os9 I$GetStt
      bcs PreviousUnavailable
      pshs X,U                  ; original offset above the path number
PreviousSeek
      tfr U,D
      subd #2*DIR.SZ
      bcc PreviousRead
      cmpx #0
      beq PreviousRestore       ; no record before the first one
      leax -1,X
PreviousRead
      tfr D,U
      lda 4,S
      os9 I$Seek
      ldu <uRegImage
      bcs PreviousRestore
      tst <abortFlag
      bne PreviousRestore
      lda 4,S
      leax uiEntry,U
      ldy #DIR.SZ
      os9 I$Read
      bcs PreviousRestore
      cmpy #DIR.SZ
      bne PreviousRestore
      ldd ,X
      tsta
      beq PreviousSkip          ; deleted file
      cmpa #$AE
      beq PreviousSkip          ; "."
      cmpd #$2EAE
      beq PreviousSkip          ; ".."
      leay playlistBuffer,U
      lbsr CCT_Leaf
      bsr CCT_TryLeaf
      bcs PreviousSkip
      leax uiCandidate,U
      leay FolderPrevious,U
      lbsr CCT_PathCopy
      bra PreviousRestore
PreviousSkip
      lda 4,S
      ldb #SS.Pos
      os9 I$GetStt
      bcc PreviousSeek
PreviousRestore
      puls X,U
      lda ,S
      os9 I$Seek
      ldu <uRegImage
      leas 1,S
      rts
PreviousUnavailable
      ldu <uRegImage
      leas 1,S
      andcc #$FE                ; no seek yet, keep the forward scan
      rts

; The old track has stopped, its mappings and blocks are gone.
; Reuse Todd's loader and the same sound path. A simultaneous
; BREAK or device error wins over the pending change.
CCT_Switch
      clr <uiChange
      lda <abortFlag
      cmpa #$FF
      lbne EXIT_CLOSE_ALL_PATHS
      tst <soundError
      lbne EXIT_CLOSE_ALL_PATHS
      clra
      lbsr CCT_LocalAbort
      lbne EXIT_CLOSE_ALL_PATHS
      clr <uiIdle
      inc <uiQuiet
      ldx <playlistPtr
      tst <playlistFlag
      bne SwitchLoad
      leax uiPlaying,U
SwitchLoad
      lbra VGM_OPEN_FILE

; Y advances in the same frame as the player. No disk operations.
; Reserve a heading on the right, then scroll the cached names under
; the cursor. In tiny windows show just the selected entry.
CCT_DrawList
      lda <uiChoice
      sta <uiScan
      lda <uiWidth
      cmpa #26
      lblo ListTiny
      lda <uiHeight
      cmpa #3
      lblo ListTiny
      cmpa #6
      bls ListSize
      lda #6
ListSize
      sta <uiDepth
      lbsr CCT_ListTop
      lda <uiTop
      sta <uiScan
      lda <uiWidth
      suba #5
      lsra
      sta <uiLeft
ListRow
      lda <uiLeft
      sta <uiCols
      lda <uiLine
      cmpa #1
      bne ListDetail
      tst uiPaused,U
      beq ListTitle
      lbsr PauseLabel
ListTitle
      ldx <uiTitle
      lbsr CCT_Text
      bra ListPad
ListDetail
      cmpa <uiDepth
      bne ListClock
; Keep status and key hints on the player side. Every row below
; the right-hand heading is available for a directory entry.
      lbsr ListMessage
      bne ListFooter
      leax ListBack,PCR
      tst <uiIdle
      beq ListFooter
      leax IdleBack,PCR
ListFooter
      lbsr CCT_Text
      bra ListPad
ListClock
      tst <uiIdle
      beq ListPlaying
      cmpa #2
      bne ListPad
      leax ListStopped,PCR
      lbsr CCT_Text
      bra ListPad
ListPlaying
      cmpa #2
      bne ListBar
      ldd <uiSecond
      lbsr CCT_Time
      ldd <uiTotal
      beq ListPad
      lda #'/
      lbsr CCT_Char
      ldd <uiTotal
      lbsr CCT_Time
      bra ListPad
ListBar
      cmpa #3
      bne ListInfo
      lda <uiLeft
      sta <uiBar
      lbsr CCT_Bar
      bra ListPad
ListInfo
      cmpa #4
      bne ListNext
      leax uiFolder,U
      lbsr CCT_Text
      bra ListPad
ListNext
      lbsr CCT_NextName
ListPad
      tst <uiCols
      beq ListDivider
      lbsr CCT_Space
      bra ListPad
ListDivider
      lda <uiWidth
      suba <uiLeft
      sta <uiCols
      leax Divider,PCR
      lbsr CCT_Text
      lda <uiLine
      cmpa #1
      bne ListFile
      leax uiLocation,U
      lbsr CCT_Text
      bra ListMore
ListFile
      bsr ListEntry
      inc <uiScan
ListMore
; CoWin and CoVDG $04 erase the old filename suffix without
; sending a string of spaces. CCT_Line resets the next column.
      lda #4
      sta ,Y+
      lda <uiLine
      cmpa <uiDepth
      beq ListDone
      lbsr CCT_Line
      lbra ListRow
ListTiny
      bsr ListMessage
      beq ListTinyName
      lbsr CCT_Text
      bra ListFill
ListTinyName
      tst uiPaused,U
      beq ListTinyFile
      lbsr PauseLabel
ListTinyFile
      bsr ListEntry
ListFill
      tst <uiCols
      beq ListDone
      lbsr CCT_Space
      bra ListFill
ListEntry
      ldb <uiScan
      cmpb <uiCount
      blo ListMark
      tstb
      bne ListDone
      leax ListEmpty,PCR
      bra ListText
ListMark
      lda #32
      cmpb <uiChoice
      bne ListName
      lda #'>
ListName
      lbsr CCT_Char
      lbsr CCT_Name
      tst ,X+
      beq ListText
      lda #'[
      lbsr CCT_Char
      lbsr CCT_Text
      lda #']
      lbra CCT_Char
ListText
      lbra CCT_Text
ListDone
      rts
Divider     fcn " | "
ListStopped fcn "Stopped"
IdleBack    fcn "B Back Q Quit"
ListBack    fcn "B Back"
; Z set for normal hints. Otherwise X = diagnostic. A and CC scratch.
ListMessage
      leax ListError,PCR
      lda <uiProblem
      cmpa #2
      bne ListStatus
      ldx uiListError,U
ListStatus
      tsta
      rts
ListError   fcn "Cannot open"
ListEmpty   fcn "(empty)"

CCT_ListTop
; The heading leaves two to five visible entries. Move
; the first index only when the selection crosses a visible edge.
      lda <uiDepth
      deca
      ldb <uiChoice
      cmpb <uiTop
      blo ListSetTop
      adda <uiTop
      cmpa <uiChoice
      bhi ListAligned
      subb <uiDepth
      addb #2
ListSetTop
      stb <uiTop
ListAligned
      rts

*******************************************************************************
* Moving the selection without redrawing the song
*
* User state, U = data, Y = start of frame. Called after a single
* Up or Down with no other layout change. D/X/flags scratch. Carry
* requests a normal one-line view. Otherwise Y advances past just
* two marker writes, or the entry rows when the list scrolls.
* CoWin uses $09 up, $06 right, $08 left and $0A down. No I/O here.
*******************************************************************************
CCT_MoveMark
      lda <uiRows
      cmpa #3
      blo MarkTiny
      lda <uiTop
      pshs A
      bsr CCT_ListTop
      lda <uiTop
      cmpa ,S+
      bne MarkScroll

; The last filename now shares the bottom row with the key hint.
; For a six-row panel the first marker is four rows up and the
; fifth is zero rows up. Skip zero-length cursor moves in either
; direction so an eight-bit counter cannot wrap to 255.
      adda <uiRows
      suba #2
      tfr A,B
      suba <uiChoice
      pshs A
      subb <uiMove
      incb
      bsr MarkUp
      bsr MarkColumn
      ldd #$2008              ; blank the old marker, then step left
      std ,Y++
      lda #9
      ldb <uiChoice
      cmpb <uiMove
      bne MarkWrite
      inca                    ; Down selected the next index
MarkWrite
      sta ,Y+
      lda #'>
      sta ,Y+
      puls B
      tstb
      beq MarkDone
      lda #10
MarkDown
      sta ,Y+
      decb
      bne MarkDown
MarkDone
      clr <uiMove             ; carry clear
      rts
MarkTiny
      orcc #1
      rts

; At an edge only the right-hand names move. Pad each to its full
; width to cover a longer old name. Stop on the final name.
MarkScroll
      sta <uiScan
      ldb <uiRows
      subb #2
      pshs B
      bsr MarkUp
MarkRow
      bsr MarkColumn
      lda <uiWidth
      suba <uiLeft
      suba #3
      sta <uiCols
      lbsr ListEntry
      lbsr ListFill
      inc <uiScan
      tst ,S
      beq MarkLast
      lda #10
      sta ,Y+
      dec ,S
      bra MarkRow
MarkLast
      leas 1,S
      clr <uiMove
      rts
MarkUp
      tstb
      beq MarkAtRow
      lda #9
MarkStep
      sta ,Y+
      decb
      bne MarkStep
MarkAtRow
      rts
MarkColumn
      lda #13
      sta ,Y+
      ldb <uiLeft
      addb #3
      lda #6
MarkRight
      sta ,Y+
      decb
      bne MarkRight
      rts

*******************************************************************************
* Browse after the last song
*
* User state. The clock is stopped, the chip restored and the song's
* mapped blocks released. Keep the session and reusable queue as
* between playlist entries. No clock polling. Sleep between input
* checks, reading directory records only on demand.
* U remains player data. D/X/Y/flags scratch. Does not return.
*******************************************************************************
CCT_IdleBrowse
      inc <uiIdle
      inc <uiDirty
      ldx #0
      stx <uiNext
      clr <playlistFlag
IdleRead
      lbsr PanelInput
      tst <uiChange
      lbne CCT_Switch
      tst <abortFlag
      bne IdleExit
      ldx #3
      os9 F$Sleep
      bcc IdleRead
IdleExit
      lbsr CCT_PanelEnd
      lbra EXIT_CLOSE_ALL_PATHS

*******************************************************************************
* Browse by screen or jump to either end of the current folder.
*
* User state. U is player data. D/X/Y and flags scratch. VTIO has
* already decoded Shift. Use the actual row count minus the heading.
* Unlike Up/Down, a page needs a full redraw. Keep the cursor row
* when possible. Never move the independent playback directory.
*******************************************************************************
BrowseRows
      lda <uiRows
      cmpa #3
      bhs BrowseHeading
      lda #2
BrowseHeading
      deca
      rts
BrowsePageUp
      bsr BrowseRows
      sta ,-S
      lda <uiChoice
      suba ,S+
      bcs BrowseBefore
      bsr BrowseChoose
      bsr BrowseRows
      sta ,-S
      lda <uiTop
      suba ,S+
      bcc BrowseSetTop
      clra
      bra BrowseSetTop
BrowsePageDown
      lda <uiCount
      cmpa #96
      bne BrowseAhead
      lda <uiChoice
      cmpa #87                ; leave room for a page and its visible rows
      blo BrowseAhead
      lbsr BrowseShift
BrowseAhead
      bsr BrowseRows
      adda <uiChoice
      ldb #5
BrowseRead
      cmpa <uiCount
      blo BrowseSet
      tst <uiDir
      bmi BrowseClamp
      pshs D
      lbsr ScanOne
      puls D
      tst <abortFlag
      lbne BrowseReturn
      decb
      bne BrowseRead
      cmpa <uiCount
      blo BrowseSet
BrowseClamp
      lda <uiCount
      deca
BrowseSet
      cmpa <uiChoice
      beq BrowseReturn
      bsr BrowseChoose
      bsr BrowseRows
      adda <uiTop
      cmpa <uiChoice
      bls BrowseSetTop
      lda <uiChoice
BrowseSetTop
      sta <uiTop
BrowseReturn
      rts

; A contains the negative distance before this cache. Seek back
; from its start. A short folder clamps at the first live name.
BrowseEarlier
      lda #$FF
BrowseBefore
      ldx <uiBase
      bne BrowseReload
      ldx <uiBase+2
      bne BrowseReload
      clr <uiTop
      clra
; A = new index in this page of names. Keep the error at an endpoint
; if the cursor did not move. Otherwise repaint the old message too.
; A marker-only update cannot erase the footer or restore a tiny view.
; Preserve registers, flags scratch. BrowseReset handles fresh pages.
BrowseChoose
      cmpa <uiChoice
      beq BrowseReturn
      sta <uiChoice
      tst <uiProblem
      beq BrowseReturn
      clr <uiProblem
      inc <uiDirty
      rts
BrowseReload
      pshs A
      lbsr BrowseReset
      puls A
      bcs BrowseReturn
; Each live entry found beyond the distance requested is a
; name to display above the selection. Clamp at the directory start.
      sta <uiBottom
      lbsr BrowseRows
      sta <uiBack
      rts

; Shift-Left can use the first cached name until the cache
; slides. Otherwise rewind the existing path for the next scan.
; U retained, D/X/Y/CC scratch. A failed seek closes our path.
BrowseTop
      clr uiRemember,U
      tst uiFind,U
      lbne BrowseFirst
      tst <uiCount
      lbeq BrowseFirst        ; allow retry after a failed directory open
      tst <uiBack
      bne BrowseRewind
      ldd <uiBase
      bne BrowseRewind
      ldd <uiBase+2
      bne BrowseRewind
      clr <uiTop
      clra
      bra BrowseChoose        ; keep a rejection on the first row
BrowseRewind
      lbsr BrowseReset
      bcs BrowseReturn
      clra
      clrb
      std <uiBase
      std <uiBase+2
      lbsr BrowsePosition
      lbcs ScanBad
      rts

; SS.Size returns the directory length in X:U. Work back from EOF
; instead of reading every file descriptor on the way to the end.
BrowseLast
      ; The last cached name may still have neighbours on disk.
      ; Only EOF proves that Shift-Right would select this same row.
      ; Leave its diagnostic visible, just as Shift-Down does.
      tst <uiDirEOF
      beq BrowseSeekLast
      lda <uiChoice
      inca
      cmpa <uiCount
      beq BrowseReturn
BrowseSeekLast
      clr uiRemember,U
      lbsr BrowseReset
      bcs BrowseReturn
      ldb #SS.Size
      os9 I$GetStt
      tfr U,D
      ldu <uRegImage
      lbcs ScanBad
      stx <uiBase
      std <uiBase+2
      lbsr BrowseRows
      sta <uiBack
      dec <uiBottom             ; -1 selects the last live name
      rts

; Find up to one screen of live names. Limit each pass to five
; probes even across deleted entries. I$Seek borrows U for the
; low word. Restore the data pointer before checking carry. Once
; aligned, reuse ScanOne for the ordinary name and attribute checks.
BrowseReverse
      ldy #5
ReverseNext
      ldx <uiBase
      ldd <uiBase+2
      subd #DIR.SZ
      bcc ReverseSeek
      cmpx #0
      beq ReverseReady
      leax -1,X
ReverseSeek
      stx <uiBase
      std <uiBase+2
      bsr BrowsePosition
      lbcs ScanBad
      pshs Y
      leax uiEntry,U
      ldy #DIR.SZ
      lda <uiDir
      os9 I$Read
      puls Y
      lbcs ScanBad
      lda ,X
      beq ReverseMore
      cmpa #$AE
      beq ReverseMore
      inc <uiBottom
      dec <uiBack
      beq ReverseReady
ReverseMore
      tst <abortFlag
      lbne BrowseReturn
      leay -1,Y
      bne ReverseNext
      rts
ReverseReady
      clr <uiBack
      bsr BrowsePosition
      lbcs ScanBad
; uiBottom began as a negative offset (-1 for the last row).
; Adding each live name makes this the new zero-based selection.
      lda <uiBottom
      bpl ReverseIndex
      clra
ReverseIndex
      inca
      sta <uiBottom
; ScanAdd follows the first N entries, stopping on the requested
; one. Deleted slots and "." never count toward this selection.
      inc <uiDirty
      lbra ScanFirst
BrowsePosition
      lda <uiDir
      ldx <uiBase
      ldu <uiBase+2
      os9 I$Seek
      ldu <uRegImage
      rts

; U = player data, D/X/Y/CC scratch. ScanBad closes on failure.
; Keep the last 48 names when the 96 slots fill. SS.Pos records
; the exact midpoint even when RBF skipped deleted slots. Copy in
; process memory, without touching the open path or its position.
BrowseMiddle
      lda <uiDir
      ldb #SS.Pos
      os9 I$GetStt
      tfr U,D
      ldu <uRegImage
      lbcs ScanBad
      stx uiMiddle,U
      std uiMiddle+2,U
      rts
BrowseShift
      ldx uiMiddle,U
      stx <uiBase
      ldx uiMiddle+2,U
      stx <uiBase+2
      leay uiNames,U
      leax 48*32,Y
      pshs X
ShiftName
      ldd ,X++
      std ,Y++
      cmpy ,S
      blo ShiftName
      leas 2,S
      lda #48
      sta <uiCount
      lda <uiChoice
      suba #48
      bcc ShiftCursor
      clra
ShiftCursor
      sta <uiChoice
      lda <uiTop
      suba #48
      bcc ShiftTop
      clra
ShiftTop
      sta <uiTop
      clr <uiMove
      inc <uiDirty
      lbra BrowseMiddle

*******************************************************************************
* Enter on a playlist while another song may still be playing
*
* User state. U = player data, uiCandidate = CR-terminated playlist
* path. D/X/Y/flags scratch. No active seek can use seekImage here.
* Save the live list counters and let Todd's loader pack the candidate
* into that scratch area. The loader owns the open path on every exit.
* Disk calls can block, so leave the clock running.
* Do not change the live list or song until the first entry passes
* the same probe as Enter on a song. Carry is internal to the probes.
*******************************************************************************
CCT_SelectList
      leax uiCandidate,U
      lda #READ.
      os9 I$Open
      lbcs BrowseProblem
      sta <playlistFilePath
; LOAD_PLAYLIST_ENTRIES reuses Todd's counters even when writing
; to seekImage. Save all three here so a rejected M3U leaves the
; current song and its next entry intact.
      ldx <playlistPtr
      ldy <playlistByteTotal
      ldb <playlistTotal
      pshs B,X,Y
      inc browseList,U
      lbsr LOAD_PLAYLIST_ENTRIES
      lda #0                    ; preserve carry from the loader
      sta browseList,U
      tst <abortFlag           ; TST preserves carry from the loader
      bne ListRestore
      bcs ListFailed
      leax seekImage,U
      lbsr ProbePath
      bcs ListRejected
      tst <abortFlag
      bne ListRestore
      leas 5,S
; From here CCT_Switch owns the change. Copy the packed paths
; including the final zero. Arrow keys now walk the new list.
      leax seekImage,U
      leay playlistBuffer,U
      sty <playlistPtr
      ldd <playlistByteTotal
      leay D,Y
      pshs Y
      ldy <playlistPtr
ListCommit
      lda ,X+
      sta ,Y+
      cmpy ,S
      bls ListCommit
      leas 2,S
      clra
      clrb
      std <uiNext
      sta <playlistCurTrack
      sta <uiProblem
      incb
      stb <playlistFlag
      lbra ChangeSong
ListRejected
      lbsr BrowseProblem       ; first song failed its probe
      bra ListRestore
ListFailed
      ; Keep the loader's reason for both widths of the Browse panel.
      stx uiListError,U
      lda #2
      sta <uiProblem
ListRestore
      puls B,X,Y
      stb <playlistTotal
      stx <playlistPtr
      sty <playlistByteTotal
      lbra ArrowDone

; User state. X = line, Y = size including CR. Return X,Y for
; the packed copy, carry set on an overlong expanded path.
; Relative names belong to the folder containing the chosen M3U.
; JoinPath uses uiCandidate, now free after opening the list.
; Preserve U. D and flags scratch. Neither working directory moves.
CCT_ListLine
      cmpy #CCT_PathMax+1
      bhi ListLong
      lda ,X
      cmpa #'/
      beq ListAbsolute
      tfr Y,D
      subd #1
      clr D,X
      leay uiLocation,U
      lbsr JoinPath
      bcs ListLong
      leax uiCandidate,U
      pshs X
      tfr Y,D
      subd ,S++
      addd #1
      tfr D,Y
ListAbsolute
      andcc #$FE
      rts
ListLong
      orcc #1
      rts

*******************************************************************************
* Find the folder we left before looking up file attributes
*
* User state. U = player data. D/X/Y and flags scratch. A parent
* can have hundreds of siblings. Read one 256-byte RBF sector per
* panel pass. Compare only names until the right page is known.
* uiFrame is free before paint. uiBase counts raw bytes, including
* deleted slots. Return to the producer between sectors. No new
* path or mapping. A failed read or seek uses ordinary ScanBad.
*******************************************************************************
CCT_FindParent
      leax uiFrame,U
      ldy #256
      lda <uiDir
      os9 I$Read
      bcs ParentEnd
      cmpy #0
      beq ParentFirst
      tfr Y,D
      bitb #DIR.SZ-1
      lbne ScanBad
      leay D,X
      pshs Y
ParentRecord
      tst ,X
      beq ParentNext
      pshs X
      leay uiEntry,U
      lbsr CCT_Leaf
      leay uiRemember,U
ParentCompare
      lbsr CCT_NameMatch
      bne ParentMiss
      leas 4,S
; Keep up to four preceding entries, just as Down would. Own
; the 32-bit seek offset, then let ScanMatch select the name.
      ldd <uiBase+2
      ldx <uiBase
      bne ParentOffset
      cmpd #5*DIR.SZ
      bls ParentZero
ParentOffset
      subd #4*DIR.SZ
      bcc ParentSeek
      leax -1,X
      bra ParentSeek
ParentMiss
      puls X
ParentNext
      ldd <uiBase+2
      addd #DIR.SZ
      std <uiBase+2
      bcc ParentAdvance
      ldd <uiBase
      addd #1
      std <uiBase
ParentAdvance
      leax DIR.SZ,X
      cmpx ,S
      blo ParentRecord
      leas 2,S
      rts
ParentEnd
      cmpb #E$EOF
      lbne ScanBad
ParentFirst
      lda uiFind,U
      cmpa #2
      beq RetryParent
      clr uiRemember,U        ; folder renamed or no longer present
ParentZero
      clra
      clrb
      ldx #0
ParentSeek
      stx <uiBase
      std <uiBase+2
      clr uiFind,U
      lbsr BrowsePosition
      lbcs ScanBad
      inc <uiDirty
      lbra ScanFirst


; Remember one descent only. The raw position of a live name
; cannot be earlier than its cache index times 32 plus uiBase.
; Deleted slots and "." can put it later. Never select by this
; estimate. CCT_FindParent must still match the actual name.
; User state, U preserved. D/X/flags scratch. No retained path.
RememberParent
      lda <uiChoice
      ldb #DIR.SZ
      mul
      addd <uiBase+2
      std uiBookmark+2,U
      ldx <uiBase
      bcc ParentHigh
      leax 1,X
ParentHigh
      stx uiBookmark,U
      rts
ForgetParent
      clra
      clrb
      std uiBookmark,U
      std uiBookmark+2,U
      rts

; CCT_OpenDir just opened the parent at zero. After a direct
; launch or another ascent there is no hint. If the directory
; changed, retry from the start once before giving up on the name.
; User state, U restored by BrowsePosition. D/X/Y/CC scratch.
SeekParent
      inc uiFind,U
      ldx uiBookmark,U
      ldd uiBookmark+2,U
      bne ParentHint
      cmpx #0
      beq ParentNoHint
ParentHint
      stx <uiBase
      std <uiBase+2
      bsr ForgetParent
      lbsr BrowsePosition
      bcs RetryParent
      inc uiFind,U
ParentNoHint
      rts
RetryParent
      lda #1
      sta uiFind,U
      clra
      clrb
      std <uiBase
      std <uiBase+2
      lbsr BrowsePosition
      lbcs ScanBad
      rts
