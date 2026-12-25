*******************************************************************************
* Tap to change songs, hold to move inside the current song
*
* Foreground only, in either view. A = Left (8) or
* Right (9). Save the first OS-9 clock sample for each direction.
* User state. U = data. D/X/Y/flags scratch throughout the panel.
* VTIO supplies the held bits in A via SS.KySns. No PIA scans or
* blocking wait for release. D.Tick wraps each second.
*******************************************************************************
CCT_Arrow
      tst <uiIdle
      bne ArrowReturn
; Two identical arrows without an observed release can be a
; single hold whose entire repeat burst arrived during disk I/O.
; Treat that ambiguity as a seek, never as a track change.
      cmpa <uiArrow
      bne ArrowFirstKey
      sta <uiSeen
      rts
ArrowFirstKey
      clr <uiSeen
      clr <uiSeeking
      sta <uiArrow
      lda <uiClock
      sta <uiMark
ArrowReturn
      rts
CCT_Held
      tst <abortFlag
      bne ArrowReturn
      ldd #SS.KySns
      os9 I$GetStt
      lbcs ArrowCancel
      ldb <uiArrow
      cmpb #8
      bne HeldRight
      bita #$20
      bra HeldCheck
HeldRight
      bita #$40
HeldCheck
      beq ArrowUp
      lda <uiMark
      suba <uiClock
      bcc HeldElapsed
      adda #60
HeldElapsed
      cmpa #18                 ; 0.3 seconds at nominal 60 Hz
      blo ArrowReturn
HeldStep
      lda <uiClock
      sta <uiMark
      tst <uiSeeking
      bne AdvancePreview
      ldd <uiSecond
      std <uiTarget
AdvancePreview
      lda #1
      sta <uiSeeking
      sta <uiTick
      lda <uiArrow
      cmpa #8
      bne SeekAhead
      ldd <uiTarget
      subd #5
      bcc Preview
      clra
      clrb
      bra Preview
SeekAhead
      ldd <uiTarget
      addd #5
      bcs ArrowReturn
      ldx <uiTotal
      beq Preview
      cmpd <uiTotal
      blo Preview
      ldd <uiTotal
      subd #1
Preview
      std <uiTarget
      rts
; SS.KySns says up now, not how long the key was down. If
; repeated but the timer missed it, preview one five-second step.
; If only one byte has arrived, allow a queued repeat to reach
; CCT_Arrow on the next pass before treating this as a tap.
ArrowUp
      tst <uiSeeking
      bne ArrowRelease
      tst <uiSeen
      bne HeldStep
      ldd #SS.Ready
      os9 I$GetStt
      lbcc ArrowReturn
      cmpb #E$NotRdy
      bne ArrowCancel
ArrowRelease
      lda <uiArrow
      clr <uiArrow
      tst <uiSeeking
      bne SeekRelease
      cmpa #8
      lbeq CCT_Previous
      lbra CCT_NextSong
; Freeze the target now. Draining input before the stop can
; take seconds under load and let playback pass the preview.
; VTIO returns the number waiting in B. Never flush the path.
SeekRelease
      sta <uiRepeat
      ldd #SS.Ready
      os9 I$GetStt
      bcs SeekCommit
      stb <uiPending
SeekCommit
      ldd <uiTarget
      std <uiSecond
      clr <uiSeeking
      lda #2                   ; separate from a new file (1)
      sta <uiChange
      lda #$FF
      lbra CCT_LocalAbort
ArrowCancel
      clr <uiArrow
      clr <uiSeeking
      inc <uiTick
      rts

*******************************************************************************
* Rewind the resident decoder only after normal queue cancellation.
* Enter in user state with U = data. No return. D/X/Y/CC scratch.
* The song blocks, filename and sound path still belong to this process.
* A real break supersedes the pending seek. A zero target simply
* restarts. Keep Browse intact. Use a private 1024-byte
* image for two banks of 256 registers, one operation and one value
* per register. Zero operation means this register has not been set.
*******************************************************************************
CCT_SeekBegin
      clr <resumeFill
      clr <uiChange
      lda <abortFlag
      cmpa #$FF
      lbne EXIT_DEALLOCATE_RAM
      tst <soundError
      lbne EXIT_DEALLOCATE_RAM
      clra
      lbsr CCT_LocalAbort
      lbne EXIT_DEALLOCATE_RAM
      clr seekPart,U
      tst uiPaused,U
      beq SeekResume
      lbsr CCT_PauseLoop
      tst <uiChange
      lbne EXIT_DEALLOCATE_RAM
      tst <abortFlag
      lbne EXIT_DEALLOCATE_RAM
      lda <uiFraction+1
      sta seekPart,U
      lda <uiActive
      sta <resumeFill
SeekResume
      lda <uiActive
      sta <uiRebuild
      ldd <uiSecond
      std <seekBase
      lbsr CCT_SeekPriority
      lda <seekLoops
      sta vgmLoopCount,U
      clra
      clrb
      std <uiLastTick
      std <uiFraction
      lda seekPart,U
      sta <uiFraction+1
      clra
      sta <seekLatch
      leax seekImage,U
      ldy #512
SeekClear
      std ,X++
      leay -1,Y
      bne SeekClear
      ldd <uiSecond
      tst seekPart,U
      beq SeekWhole
      addd #1
SeekWhole
      std <seekLeft
      bne SeekWaiting
      bsr CCT_FinishLoops
SeekWaiting
      inc <uiDirty
      lbra CCT_PLAYER_READY

; Q F keeps finite repeats. A paused worker must first find its
; original position, even inside a repeat. An endless
; song stops at the next loop boundary after the target. User
; state, all registers preserved, flags scratch.
CCT_FinishLoops
      tst <uiFinish
      beq SeekLimitDone
      tst vgmLoopCount,U
      bpl SeekLimitDone
      clr vgmLoopCount,U
SeekLimitDone
      rts

; CCT_QUEUE has saved B,X,Y. Remember the latest value, with
; no chip writes or queue mappings during the silent decode.
; Bank 1 uses indices 256..511. Return via CCT_ACCEPTED with
; carry clear. U and source cursors preserved, A scratch.
CCT_Remember
      clr quietLoop,U          ; a remembered write also rules out grouping
      leax seekImage,U
      cmpb #CCT_GMC
      beq SeekGMC
      cmpb #CCT_OPL1
      bne SaveRegister
      leax 256,X
SaveRegister
      tfr B,A
      ldb <eventValue
      abx
      bra SaveValue
; SN76489 latch bytes have bit 7 set. Bits 6..4 select the
; register. Keep each latch followed by its continuation byte.
SeekGMC
      lda <eventValue+1
      bpl SeekData
      anda #$70
      sta <seekLatch
      bra SeekIndex
SeekData
      lda <seekLatch
      inca
SeekIndex
      tfr A,B
      abx
      lda #CCT_GMC
SaveValue
      sta ,X
      lda <eventValue+1
      sta 512,X
      lbra CCT_ACCEPTED

; User state. D = samples in one complete write-free loop.
; The register image cannot change. Count more passes here instead
; of unmapping and rereading the same wait for every sample.
; CCT_WAIT_SAMPLES owns the fraction and the seek countdown. Its
; last call restores the image and applies Finish at the target.
; Preserve X,Y,U. D scratch. Carry set on cancellation or error.
CCT_SeekRest
      pshs D,X                 ; keep the length of a single pass
      lbsr CCT_RestSpan
      tfr D,X                  ; one pass or a group shorter than two ticks
SeekRestNext
      tst <abortFlag
      bne SeekRestCancel
      ldd <seekLeft
      beq SeekRestDone         ; last wait reached the target with carry clear
      cmpd #1
      bhi SeekRestGroup
      ldd <songTick
      cmpd #60-2               ; within two ticks of the target
      blo SeekRestGroup
      ; Near the target, stop at the first whole pass that reaches
      ; it. At most 2 * 736 single-sample passes, with no remaps.
      ldd ,S
      bra SeekRestWait
SeekRestGroup
      tfr X,D
SeekRestWait
      lbsr CCT_WAIT_SAMPLES
      bcc SeekRestNext
SeekRestCancel
      orcc #1
SeekRestDone
      puls D,X,PC

; Enter from CCT_WAIT_SAMPLES with X saved, Y at the next command.
; A wait may cross a second boundary. Keep excess ticks and samples
; for the next deadline, including the tail of a long $61 wait.
; Return with X/Y/U preserved. D scratch, carry means cancel/error.
CCT_SeekWait
      ldd <songTick
SeekSecond
      cmpd #60
      blo SeekMore
      subd #60
      ; loopTick belongs to the previous second. Measure afresh
      ; at the next jump instead of subtracting across this reset.
      clr quietLoop,U
      ldx <seekLeft
      leax -1,X
      stx <seekLeft
      beq SeekReady
; No queue publications yet. Check controls once per reconstructed
; second, keeping the excess ticks and both decoder cursors intact.
      pshs D,Y
      lbsr RefillKeys
      puls D,Y
      tst <abortFlag
      beq SeekSecond
      orcc #1
      puls X,PC
SeekMore
      std <songTick
      clrb
      puls X,PC
SeekReady
      lbsr CCT_FinishLoops
      puls X
      pshs D,X,Y
      ldd <samplesLeft
      pshs D
      clra
      clrb
      std <songTick
      std <samplesLeft
      bsr CCT_RestoreImage
      puls D
      std <samplesLeft
      puls D,X,Y
      std <songTick
      rts

; The first queue block holds the entire image. Use normal paced
; output, never a burst of direct port writes. Replay OPL3 mode
; first, key-on registers last. Restore the SN latch selected by
; the file so a subsequent continuation still updates that voice.
; User state, U preserved. D/X/Y scratch, carry from CCT_QUEUE.
CCT_RestoreImage
      leax seekImage,U
      ldy #$105
      lbsr SeekEmit
      bcs EmitDone
      ldy #$104
      lbsr SeekEmit
      bcs EmitDone
      ldy #0
EmitBank
      tfr Y,D
      cmpb #$B0
      blo EmitNext
      cmpb #$BF
      bls EmitSkip
EmitNext
      lbsr SeekEmit
      bcs EmitDone
EmitSkip
      leay 1,Y
      cmpy #512
      blo EmitBank
      ldy #$B0
EmitKeys
      lbsr SeekEmit
      bcs EmitDone
      leay 1,Y
      cmpy #$C0
      bne EmitCheck
      ldy #$1B0
EmitCheck
      cmpy #$1C0
      blo EmitKeys
      lda <vgmChipType
      cmpa #'G
      bne EmitOK
      clra
      ldb <seekLatch
      tfr D,Y
      leax D,X
      lda 512,X
      bpl EmitOK               ; no latch yet during an opening rest
      sta <eventValue+1
      ldb #CCT_GMC
      lbra CCT_QUEUE
EmitOK
      clrb
EmitDone
      rts
SeekEmit
      tfr Y,D
      stb <eventValue
      pshs X
      leax D,X
      ldb ,X
      beq EmitEmpty
      clr ,X                   ; do not repeat the OPL mode registers
      lda 512,X
      sta <eventValue+1
      puls X
      lbsr CCT_QUEUE
      rts
EmitEmpty
      clrb
      puls X,PC

*******************************************************************************
* A short CCT fits in the queue, so its end marker gives us a
* duration before playback. For a larger CCT, keep the total from
* CCT_MeasureBlock. A VGM with no sample count can reach this point
* after sound starts. Switch from elapsed time to a bar then.
*
* User state, U = player. D/X/CC scratch. Preserve Y. Seeking
* restarts songTick at the target, so include that offset. Round up fractional
* seconds. Each 16-bit wrap adds 1092 seconds plus 16 ticks.
*******************************************************************************
CCT_Duration
      tst <seekLoops           ; no finite length for endless playback
      bmi DurationDone
      ldd <uiTotal
      bne DurationDone
      ldd <songTick
      ldx <seekBase
      addb seekPart,U
      adca #0
      bcc DurationWrap
      inc <uiWrap
DurationWrap
      tst <uiWrap
      beq DurationFraction
      dec <uiWrap
      leax 1092,X
      addd #16
      bcc DurationWrap
      inc <uiWrap              ; carry means another full 65536 ticks
      bra DurationWrap
DurationFraction
      cmpd #60
      blo DurationTail
      subd #60
      leax 1,X
      bra DurationFraction
DurationTail
      cmpd #0
      bne DurationRound
      ldd <samplesLeft
      beq DurationSave
DurationRound
      leax 1,X
DurationSave
      stx <uiTotal
      inc <uiDirty
DurationDone
      rts


*******************************************************************************
* Give the silent decoder or one page turn time between disk reads.
*
* User state, U = player, D/X/Y/CC scratch. Only our own process
* changes. F$GPrDsc borrows the first 512 bytes of the image just
* before SeekClear, during CCT load or queue fill, or on a Browse pass.
* No live register image occupies it at any of these points.
* Save the actual launch priority, including any
* Shell override. Leave lower-priority jobs and higher ones alone.
* The first Running poll, CCT_CANCEL or the BREAK exit restores it.
* CCT_LOADER_READ_FILE_EOF and CCT_ReturnSong cover a measured load.
* PanelInput restores it after a page turn. A failed query or raise
* leaves the caller running at ordinary speed.
*******************************************************************************
CCT_SeekPriority
      os9 F$ID
      bcs PriorityDone
      leax seekImage,U
      os9 F$GPrDsc
      bcs PriorityDone
      ldb P$Prior,X
      cmpb #128
      bne PriorityDone
      stb <seekPrior
; With the 6400-read test, 132, 136 and 140 took roughly
; 32, 22 and 17 seconds to restart near 47s in dense OPL trials.
; Leave the 24-block reserve intact for the return to priority 128.
      ldb #140
      os9 F$SPrior
      bcs PriorityDone
      sta <seekPID
PriorityDone
      rts

; User state. Preserve U and Y (running clock). D/CC scratch.
; Retry on the next poll if OS-9
; refuses restoration. An exit always retires this process.
CCT_NormalPriority
      lda <seekPID
      beq PriorityDone
      ldb <seekPrior
      os9 F$SPrior
      bcs PriorityDone
      clr <seekPID
      rts

*******************************************************************************
* Leave Shell the first byte of its next command
*
* VTIO may continue repeating Right even after it queues BREAK. Shell
* treats Right as recall. A snapshot before key-up misses those repeats.
* The clock has stopped. Give this
* gesture time to end while the foreground player still owns the input.
*
* User state. U = player data. D/X/Y/CC scratch. A status failure
* leaves the queue alone. Never let a held key keep Shell waiting
* indefinitely. Background play never uses this routine.
*******************************************************************************
; A worker calls this for a recorded S$Abort. The launcher also
; checks after reaping its child, including a cancelled Finish.
; Require the owned reader and quit-byte checks in CCT_BreakTail; an
; ordinary queue without a quit byte belongs to Shell.
CCT_BreakKeys
      lda <uiArrow
      bne BreakArrow
      tst <uiPending
      beq BreakSettle
      lda <uiRepeat
BreakArrow
      sta <uiArrow
      ldb #12                 ; at most twelve two-tick sleeps
BreakRelease
      pshs B
      ldx #2
      os9 F$Sleep
      ldd #SS.KySns
      os9 I$GetStt
      puls B
      bcs BreakDone
      bita #$60               ; VTIO Left and Right
      beq BreakSettle
      decb
      bne BreakRelease
BreakSettle
      ; Allow the last scan to post the quit byte and any final repeat.
      ldx #3
      os9 F$Sleep
      ldd #SS.KySns
      os9 I$GetStt
      bcs BreakDone
      leax uiOptions,U
      ldd #SS.Opt
      os9 I$GetStt
      bcs BreakDone
      ldd #SS.Ready
      os9 I$GetStt
      bcs BreakDone
      tstb
      beq BreakDone
      stb <uiPending
      lbsr CCT_SeekPriority
      lbsr CCT_BreakTail
BreakDone
      rts

*******************************************************************************
* Read one command without changing Shell's echo
*
* F$Fork and I$Dup share Shell's SCF options. S$Kill can prevent
* restoration between clearing PD.EKO and reading a key. Open a
* separate path to the same keyboard. Only that path loses echo.
* SCF needs a system page for its buffer, so borrow it only after
* SS.Ready and release it before a key can trigger any disk access.
*******************************************************************************
; Foreground user state. U preserved, D/X/Y scratch. Return a command
; in uiKey with carry clear. Carry set means only repeats or a
; failed request. F$Exit closes the private path on forced exit.
CCT_KeyByte
      bsr OpenKeys
      lbcs KeyDone
      pshs A
; At release VTIO may already have dozens of arrow bytes. Use one
; private path for this bounded prefix. Read only one byte at a time
; so the first different command stays in uiKey and its answer stays
; in VTIO. A later repeat outside the snapshot is a new gesture.
KeyNext
      lda ,S
      bsr KeyReadByte
      bcs KeyClose
      tst <uiPending
      beq KeyClose
      lda <uiKey
      cmpa <uiRepeat
      bne KeyAccept
      dec <uiPending
      beq KeyEmpty
      tst <abortFlag
      bne KeyEmpty
      ldd #SS.Ready
      os9 I$GetStt
      bcc KeyNext
KeyEmpty
      orcc #1
      bra KeyClose
KeyAccept
      andcc #$FE
      bra KeyClose

; Return the private path in A, carry clear. Caller stacks A for
; KeyClose. On failure close any path already opened, carry set.
OpenKeys
      leax uiOptions,U
      ldd #SS.Opt
      os9 I$GetStt
      bcs KeyDone
      ; SS.DevNm returns a high-bit-terminated descriptor name.
      ; The next paint rebuilds uiFrame, so use it for /name now.
      leax uiFrame,U
      lda #'/
      sta ,X+
      ldd #SS.DevNm
      os9 I$GetStt
      bcs KeyDone
      leax uiFrame,U
      lda #READ.
      os9 I$Open
      bcs KeyDone
      pshs A
      ; Reject a window alias that opened a different device. The
      ; readiness check and the read must use the same VTIO queue.
      leax uiFrame,U
      ldb #SS.Opt
      os9 I$GetStt
      bcs KeyClose
      ldd PD.TBL-PD.OPT,X
      cmpd uiOptions+PD.TBL-PD.OPT,U
      bne KeyMismatch
      ; Keep Shell's input conventions. Change only the copy sent
      ; to the new path. No restore is required on the shared path.
      leax uiOptions,U
      clr PD.EKO-PD.OPT,X
      lda ,S
      ldb #SS.Opt
      os9 I$SetStt
      bcs KeyClose
      puls A,PC

; A = private keyboard path. Return carry from SCF.
KeyReadByte
      leax uiKey,U
      ldy #1
      os9 I$Read
      rts

; All exits after open share this close. S points to the saved
; path, then the caller PC. Preserve carry and B through cleanup.
KeyClose
      puls A
      pshs CC,B               ; Close must not hide the read result
      os9 I$Close
      ; On stock EOU, closing the private path can clear V.LPRC.
      ; VTIO then queues BREAK without signalling us while a key
      ; waits for refill. A zero-byte read on stdin names this
      ; worker again without taking a byte or changing Shell echo.
      ; SS.Ready alone leaves V.LPRC zero. Keep the original read
      ; result even if this best-effort request fails.
      clra
      ldy #0
      os9 I$Read
      puls CC,B,PC
KeyMismatch
      orcc #1
      bra KeyClose
KeyDone
      rts

*******************************************************************************
* BREAK and an arrow can be down together. Stock VTIO can queue
* Right, BREAK, Right or Right, BREAK, BREAK. The next byte could
* equally be the first letter of a Shell command. SS.Ready gives
* only a count. Inspect a copy of this path's queue before reading.
*
* User state after sound teardown. U = player data. D/X/Y/CC scratch.
* Reuse the retired seek image for a DAT image and one VTIO page.
* F$CpyMem reads only. The driver still owns both ring pointers.
* Stop on any copy error, layout mismatch or unexpected short count.
* Only the foreground panel reads this path. Typing can append to
* the queue but never increases the number we will read.
*******************************************************************************
BreakDAT    equ seekImage
BreakPage   equ BreakDAT+16
BreakCount  equ BreakPage+256
BreakPrefix equ BreakCount+1
; Level II CoCo VTIO offsets from cocovtio.d, relative to V$STAT.
KeyEnd      equ $33
KeyRead     equ $34
KeyBuffer   equ $80

CCT_BreakTail
; Like NitrOS-9 smap, start with system block zero. D.SysDAT
; points inside that block at the eight 16-bit system mappings.
      clra
      leax BreakDAT,U
      ldb #16
BreakZero
      sta ,X+
      decb
      bne BreakZero
      ldx #D.SysDAT
      ldy #2
      lbsr BreakCopy
      lbcs TailDone
      ldx BreakPage,U
      lbeq TailDone
      cmpx #$1FF0
      lbhi TailDone
      ldy #16
; Level II copies the caller's DAT list before moving any data.
; The returned system list can therefore replace our zero list.
      pshs U
      leau BreakDAT,U
      tfr U,D
      os9 F$CpyMem
      puls U
      lbcs TailDone
; SS.Opt returned the table address for STDIN. Follow V$STAT
; and require VTIO's back pointer and last reader to agree.
      ldx uiOptions+PD.TBL-PD.OPT,U
      lbeq TailDone
      cmpx #$FDFC
      lbhi TailDone
      leax V$STAT,X
      ldy #2
      lbsr BreakCopy
      lbcs TailDone
      ldx BreakPage,U
      lbeq TailDone
      cmpx #$FD00             ; never copy the vector or I/O area
      lbhi TailDone
      ldy #256
      lbsr BreakCopy
      lbcs TailDone
      ldx BreakPage+V.PORT,U
      cmpx uiOptions+PD.TBL-PD.OPT,U
      lbne TailDone
      os9 F$ID
      lbcs TailDone
      cmpa BreakPage+V.LPRC,U
      beq TailReader
; During the first file read VTIO can still name our launcher.
; Only its foreground worker may act for that waiting parent. Check
; the live parent link before reading and never accept an orphan.
      tst <uiWorker
      lbeq TailDone
      lbsr CCT_ParentPID
      lbcs TailDone
      lbeq TailDone
      cmpa BreakPage+V.LPRC,U
      bne TailDone
TailReader
; V.EndPtr is the next free slot. V.InpPtr is the next unread
; slot. Their difference modulo 128 must cover the original tail.
      ldd BreakPage+KeyEnd,U
      bita #$80
      bne TailDone
      tstb
      bmi TailDone
      suba BreakPage+KeyRead,U
      anda #$7F
      cmpa <uiPending
      blo TailDone
      sta BreakCount,U
      bsr TailDeferred
; Use one private path for the validated tail, even if a held
; arrow queued many repeats. Never use the panel's repeat filter
; here. Each read must match the inspected VTIO prefix below.
      lbsr OpenKeys
      bcs TailDone
      pshs A
; Bound the scan to the original SS.Ready snapshot. Each SCF
; read advances one entry. A new byte at the back stays queued.
TailNext
      tst BreakPrefix,U
      beq TailCheck
      dec BreakPrefix,U
      bra TailMatch
TailCheck
      ldb BreakPage+KeyRead,U
      leax BreakPage+KeyBuffer,U
      lda B,X
      tst <uiArrow            ; a lone BREAK does not authorize an arrow
      beq TailQuit
      cmpa <uiArrow
      beq TailMatch
TailQuit
      cmpa uiOptions+PD.QUT-PD.OPT,U
      bne TailClose
TailMatch
      ldd #SS.Ready
      os9 I$GetStt
      lbcs TailClose
      cmpb BreakCount,U
      blo TailClose
      lda ,S
      lbsr KeyReadByte
TailRead
      lbcs TailClose
      dec BreakCount,U
      lda BreakPage+KeyRead,U
      inca
      anda #$7F
      sta BreakPage+KeyRead,U
      dec <uiPending
      bne TailNext
TailClose
      lbra KeyClose
TailDone
      rts

; A deferred key can leave later commands in VTIO. For example,
; B is in uiKey and the ring holds Q, S, BREAK, d, i, r. Count
; only Q and S here. TailQuit handles BREAK and leaves dir to Shell.
; Foreground exit, B = validated read index. Scan only the original
; snapshot, at most 127 bytes. The refill latch survives accepting
; the deferred key until SS.Ready reports empty. A launcher that
; reaped its worker also owns the console. In either case require
; a matching quit byte before authorizing any extra reads. D/X/flags scratch, U/Y preserved.
TailDeferred
      clr BreakPrefix,U
      tst <uiKey
      bne TailDeferredScan
      tst uiDeferred,U
      beq TailDone
TailDeferredScan
      leax BreakPage+KeyBuffer,U
      lda <uiPending
      sta BreakPrefix,U       ; unread count, zero if the search fails
      lda uiOptions+PD.QUT-PD.OPT,U
TailFindQuit
      cmpa B,X
      beq TailFoundQuit
      incb
      andb #$7F
      dec BreakPrefix,U
      bne TailFindQuit
      rts
TailFoundQuit
      lda <uiPending
      suba BreakPrefix,U
      sta BreakPrefix,U
      rts

; X = system address, Y = count. Copy to BreakPage, preserve U.
; D scratch. Carry set on failure.
BreakCopy
      pshs U
      leau BreakDAT,U
      tfr U,D
      leau 16,U
      os9 F$CpyMem
      puls U,PC

*******************************************************************************
* Space in the player, Browse or the quit question
*
* User state, U = player data, D/X/Y/CC scratch. A sustained note
* would ring if we only stopped the clock. As on seek, mute and
* unmap the song. Keep the queue blocks for reuse on resume.
* Ignore Space after EOF. Background playback never reads keys.
*******************************************************************************
CCT_SpaceKey
      tst <uiIdle
      bne SpaceReturn
      tst <abortFlag
      bne SpaceReturn
      clr <uiArrow
      clr <uiSeeking
      inc <uiDirty
      tst uiPaused,U
      bne SpaceResume
      inc uiPaused,U
      lda #2
      sta <uiChange
      lda #$FF
      lbra CCT_LocalAbort
SpaceReturn
      rts
SpaceResume
      clr uiPaused,U
      rts

; Enter after CCT_CANCEL. The worker still owns the loaded song
; and directory. Sleep between ordinary panel passes. Enter on a
; new song uses the normal switch. BREAK and Stop abandon the
; retained view through final cleanup. F gives Shell its prompt
; before rebuilding the current track. U retained, D/X/Y/CC scratch.
CCT_PauseLoop
      lbsr PanelInput
      tst <abortFlag
      bne SpaceReturn
      tst uiPaused,U
      beq SpaceReturn
      ldx #3
      os9 F$Sleep
      bcc CCT_PauseLoop
      tst <abortFlag
      bne SpaceReturn
      stb <abortFlag
      rts

*******************************************************************************
* Rebuild successive OPL writes without parsing each opcode twice.
*
* CCT_QUEUE remembered the first register. As in CCT_OPL_MORE, take
* only complete commands of the same bank inside this song mapping.
* Leave a split record, a bank change or a wait to Todd's decoder.
* User state, U = player, B = operation, Y = next command. Advance
* Y, restore saved X, clear carry. D scratch. No driver or port I/O.
*******************************************************************************
CCT_RememberRun
      stb <oplBank
      ldd <vgmBufferEndPtr
      subd #2
      std <oplLimit
      leax seekImage,U
      ldb <oplBank
      cmpb #CCT_OPL1
      bne RememberNext
      leax 256,X
RememberNext
      cmpy <oplLimit
      bhs RememberDone
      tst <abortFlag
      bne RememberDone
      lda ,Y
      cmpa <oplCommand
      bne RememberDone
      leay 1,Y
      ldb ,Y+
      pshs X
      abx
      lda <oplBank
      sta ,X
      lda ,Y+
      sta 512,X
      puls X
      bra RememberNext
RememberDone
      clrb
      puls X,PC
