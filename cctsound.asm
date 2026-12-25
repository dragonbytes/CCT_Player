*******************************************************************************
* CCT Player sound delivery for NitrOS-9 Level II
*
* A disk transfer can keep cctplay off the CPU past a note's end. Give
* OS-9 the next few writes in advance. Clock can now deliver a key-off
* while Shell is running. The file decoder stays in cct_os9.asm.
*
* Read Prepare, Publish, IRQ and Stop in that order. U points to our
* working data during playback. The clock never reads user memory.
*******************************************************************************
H6309 equ 1
      include os9.d
      include scf.d
      include cct.d

      mod End,Name,Drivr+Objct,ReEnt,Entry,MemSize
      fcb UPDAT.+SHARE.
Name  fcs "CCTOut"
      fcb 6

; IOMan owns this page. During streaming only Publish moves Tail. IRQ
; moves Head. A record is deadline (2), operation (1), register:value (2).
Banks       equ 24           ; up to 38,400 records, allocated as needed
Budget      equ 22           ; limit the work per clock interrupt
Window      equ $A000        ; system task slot 5, used only during Copy
      org V.USER
Packet      rmb Vi.PkSz
HasIRQ      rmb 1
HasTimer    rmb 1
State       rmb 1
Chip        rmb 1
Slot        rmb 1
Tick        rmb 2            ; frequent accesses fit a short U offset
Head        rmb 1
Tail        rmb 1
Count       rmb 1            ; published blocks ready for playback
Limit       rmb 1
OldControl  rmb 1
OldPIA      rmb 1
; Start initializes this pair together. Keep AtStart second.
Extended    rmb 1            ; 2 or 3 after Space, 1 on return, then 0
AtStart     rmb 1
Cursor      rmb 2
Blocks      rmb Banks        ; physical block numbers from F$AllRAM
BlocksEnd   equ .
NextEvent   rmb 2
CacheLimit  rmb 2
SystemBlock rmb 1
Cutoff      rmb 2            ; first deadline held back this pass
FirstTick   rmb 2            ; deadline at head when this pass began
Cache       rmb 8*CCT_Record
CacheEnd    equ .
Owner       rmb 2            ; system path descriptor, zero before open
TransferPID rmb 1            ; parent PID for a single authorized handoff
SongBits    rmb 32           ; one bit per physical 8 KiB block
FinishPass  rmb 1            ; IRQ treats the next loop marker as End
OldRoute    rmb 1            ; Mega Mini audio source 0..7, negative if absent
MemSize     equ .
Entry lbra Init
      lbra Bad
      lbra Bad
      lbra Playback
      lbra Control
      lbra Shutdown
Bad   comb
      ldb #E$UnkSvc
      rts
; System state. CCTMan supplies Y = path, U = device storage.
; Only the owning path can stop playback. In particular the old
; launcher can close on Q then F without muting the worker.
; Return carry/B from shutdown. D/X/Y scratch.
Control
      cmpa #SS.Open
      beq Open
      cmpa #SS.Close
      bne Bad
      cmpy Owner,U
      bne Ignore
      clr Owner,U
      clr Owner+1,U
      lbra Shutdown
Ignore clrb
      rts
; The first open is exclusive. A foreground launcher may authorize
; one child to replace its path. Verify the kernel parent before
; changing Owner. Failed opens leave the old path in control.
Open  tst HasTimer,U
      lbeq Busy              ; owner closed, pending final detach
      ldx <D.Proc
      ldd Owner,U
      beq First
      lda P$PID,X
      lbeq Busy
      cmpa TransferPID,U
      lbne Busy
      clr TransferPID,U
      sty Owner,U
      clrb
      rts
First sty Owner,U
      ldx PD.RGS,Y
; Shell+ waits for the new child on a foreground launch. A shared
; keyboard path alone also matches "&". Sample the OS-9 wait queue
; once, before any UI calls. This walk is read-only, in system state,
; outside IRQ, with no blocking calls. At most one link per process.
; Return Y=1 for ownership only, Y=2 if our parent is waiting for
; its newest child (us). Never change parent or scheduler state.
      lda #1
      pshs X,U
      ldx <D.Proc
      ldb P$PID,X
      beq NoShell
      ldu <D.WProcQ
WaitParent
      cmpu #0
      beq NoShell
      cmpb P$ID,U
      beq ParentFound
      ldu P$Queue,U
      bra WaitParent
ParentFound
      ldb P$ID,X
      cmpb P$CID,U
      bne NoShell
      inca
NoShell
      puls X,U
      sta R$Y+1,X
      clr R$Y,X
      clrb
      rts
; Transfer authorizes one open while idle. The launcher cannot know
; its child's PID before F$Fork. Open compares the child's kernel parent
; with this PID and consumes the permission on success.
; System state. Check the system path before dispatch. PD.RGS
; points to the caller's saved registers for this call only.
; Return carry/B on failure. D/X/Y scratch, U = IOMan storage.
Transfer
      tst State,U
      lbne Busy
      ldx <D.Proc
      lda P$ID,X
      sta TransferPID,U       ; expires at handoff or device detach
      clrb
      rts
Playback
      cmpy Owner,U
      lbne Busy
      ldy PD.RGS,Y
      lda R$B,Y
      cmpa #CCT_Transfer
      beq Transfer
      cmpa #CCT_SongBlock
      lbeq SongBlock
      cmpa #CCT_EndSong
      lbeq EndSong
      cmpa #CCT_Borrow
      lbeq Borrow
      cmpa #CCT_Publish
      lbeq Publish
      cmpa #CCT_Prepare
      lbeq Prepare
      cmpa #CCT_Stop
      lbeq Stop
      cmpa #CCT_FinishPass
      beq FinishLoop
      cmpa #CCT_Status
      beq ReadStatus
      comb                     ; carry set
      ldb #E$UnkSvc
      rts
; Only the owner can reach this request. A single byte store tells
; IRQ where to stop without editing any block that it might be reading.
FinishLoop
      sta FinishPass,U
      clrb
      rts
ReadStatus
; A held key needs wall time even when the score is resting.
; Return the NTSC clock's down counter in saved A. System state,
; DP = kernel page. This byte is for the panel only, never IRQ.
      ldd Tick,U
      std R$Y,Y
      lda <D.Tick
      sta R$A,Y
; Return the ready count in the formerly zero high byte of X.
; The low byte remains the playback state. IRQ may consume a block
; between these reads. Only the display uses Count as a hint.
      lda Count,U
      ldb State,U
      std R$X,Y
      bra OK

; Close runs for both normal and forced exit. Unregister callbacks
; before freeing any blocks. The termination vector also calls
; Shutdown on detach. Skip each removal that already succeeded.
; Stop alone is sufficient between tracks. On final close even an
; empty queue needs Term because Clock still holds our packet address.
; U = device page. D/X/Y scratch. Carry and B preserve the first error.
Shutdown
      bsr Term
      bcs Return
      lbsr FreeQueue
      bcs Return
      lbra FreeSong
Poll  fcb 0,1,10

*******************************************************************************
* Joining the OS-9 clock
*
* F$IRQ registers our poll entry. F$VIRQ tells Clock when to set its
* flag. If that second call fails, undo the first before returning.
*******************************************************************************
; System Init and callback removal (Term). U = driver data.
; D/X/Y and flags scratch.
; Carry and B report OS errors. Remove the timer before the IRQ so a
; pending clock can never call a handler after its storage is freed.
; Clear only our own bytes. IOMan owns the header below V.USER.
Init  clra
      ldy #MemSize-V.USER
      leax V.USER,U
Clear sta ,X+
      leay -1,Y
      bne Clear
      ; Copy must be able to run with system slot 5 switched out.
      leax Mapped,PCR
      cmpx #$C000
      bhs CheckData
      leax Restored,PCR
      cmpx #Window
      bhi Invalid
CheckData
      cmpu #$C000
      bhs InitData
      leax MemSize,U
      cmpx #Window
      bhi Invalid
InitData
      lda #$80
      sta Packet+Vi.Stat,U
      ldd #1
      std Packet+Vi.Rst,U
      leax Packet+Vi.Stat,U
      tfr X,D
      leax Poll,PCR
      leay IRQ,PCR
      os9 F$IRQ
      bcs Return
      inc HasIRQ,U
      ldd #1
      tfr D,X
      leay Packet,U
      os9 F$VIRQ
      bcc Ready
      pshs CC,B
      bsr RemoveIRQ
      puls CC,B,PC
Ready inc HasTimer,U
OK    clrb
Return rts

Term  lbsr Stop
      tst HasTimer,U
      beq RemoveIRQ
      ldx #0
      leay Packet,U
      os9 F$VIRQ
      bcs Return
      clr HasTimer,U
RemoveIRQ
      tst HasIRQ,U
      beq OK
      leax Packet+Vi.Stat,U
      tfr X,D
      ldx #0
      leay IRQ,PCR
      os9 F$IRQ
      bcs Return
      clr HasIRQ,U
      bra OK

Invalid ldb #E$BMode
      bra Error
Busy  ldb #E$DevBsy
Error orcc #1
      rts

; Only Shutdown releases the queue. Retain blocks for reuse
; between tracks. Term already stopped the chip and excluded the IRQ.
FreeQueue
      leay Blocks,U
Free  ldb ,Y
      beq SkipFree           ; retry past blocks freed on a previous call
      clra
      tfr D,X
      ldb #1
      os9 F$DelRAM
      bcs ReturnFree
SkipFree
      clr ,Y+
      leax BlocksEnd,U
      pshs X
      cmpy ,S++
      blo Free
Closed
      clrb
ReturnFree
      rts

; Set up one track before the first deadline
;
; X in the saved frame holds slot and chip. Validate the combination
; before selecting hardware. Save the CART audio bit, the Mega Mini
; source if present and the PSG control byte if used. The user process
; handles OPL detection and its reset delay with interrupts enabled.
Prepare
      tst State,U
      bne Busy
      ldd R$X,Y
      cmpb #CCT_OPL0
      bne Cartridge
      cmpa #4
      bne Invalid
      bra Config
Cartridge
      cmpa #4
      bhs Invalid
      cmpb #CCT_PSG
      beq Config
      cmpb #CCT_GMC
      bne Invalid
Config
      sta Slot,U
      stb Chip,U
      ldx #Window
      stx Cursor,U
      leax CacheEnd,U
      stx NextEvent,U
      stx CacheLimit,U
      clr Head,U
      clr Tail,U
      clr Count,U
      clr FinishPass,U
      pshs CC
      orcc #$50
      lda >$FF23
      anda #8
      sta OldPIA,U
      lda >$FF23
      ora #8
      sta >$FF23
      lda #$FF
      sta OldRoute,U
      tst R$Y,Y               ; high byte = result of Todd's OPL probe
      beq RouteDone
      lda >mpi_reg
      pshs A
      lbsr ReadRoute
      stb OldRoute,U
      ora Slot,U               ; physical source 0..3 or YMF262 source 4
      sta >mmmpi_extended_reg
      puls A
      sta >mpi_reg
RouteDone
      lda Chip,U
      cmpa #CCT_OPL0
      beq ConfigDone
      lbsr SelectSlot
      lda Chip,U
      cmpa #CCT_PSG
      bne InitGMC
      lda >psg_control_reg
      sta OldControl,U
      lda R$Y+1,Y
      anda #1
      sta >psg_control_reg
      bra InitDone
InitGMC
      lbsr SN76489_ALL_SOUND_OFF
InitDone
      stb >mpi_reg
ConfigDone
      lda #CCT_Filling
      sta State,U
      puls CC
      clrb
      rts

*******************************************************************************
* Giving the decoder a block and handing it back to the clock
*
* A disk job may keep the player waiting much longer than one tick.
* Allocate ordinary 8 KiB blocks rather than reserving scarce system
* pages. Only the driver owns the list. Tail is private to the decoder
* until Publish increments Count. IRQ returns space by advancing Head.
*******************************************************************************
; System state. Y = caller frame. Return physical block in saved X,
; carry/B on error. D,X,Y scratch, U preserved. IRQ can only make more
; room during F$AllRAM. A busy player sleeps with interrupts enabled.
Borrow
      lda State,U
      beq Inactive
      cmpa #CCT_Running
      bhi Inactive
      ldb Count,U
      cmpb #Banks
      lbhs Busy
      leax Blocks,U
      ldb Tail,U
      abx
      clra
      ldb ,X
      bne GiveBlock
      ldb #1
      os9 F$AllRAM
      bcs ReturnBlock
      stb ,X
GiveBlock
      std R$X,Y
      clrb
ReturnBlock
      rts

; System state. X = 1 starts playback at End, at a timed handoff
; or on resume. A full queue also starts without an explicit request.
; End or Slice terminates a partial block. D,X,Y scratch.
; Mask only this publication. No OS calls.
Publish
      pshs CC
      orcc #$50
      lda State,U
      beq Rejected
      cmpa #CCT_Running
      bhi Rejected
      ldb Count,U
      cmpb #Banks
      bhs Rejected
      leax Blocks,U
      ldb Tail,U
      tst B,X
      beq Rejected
      incb
      cmpb #Banks
      blo SaveTail
      clrb
SaveTail
      stb Tail,U
      inc Count,U
      cmpa #CCT_Running
      beq Published
      ldb Count,U
      cmpb #Banks
      beq Start
      ldx R$X,Y
      beq Published
Start ldd #1
      std Extended,U        ; clear Extended and set adjacent AtStart to 1
      std Packet+Vi.Cnt,U
      ldd #$FFFF
      std Tick,U
      lda #CCT_Running
      sta State,U
Published
      puls CC
      clrb
      rts
Rejected
      puls CC
Inactive
      ldb #E$NotRdy
      lbra Error

*******************************************************************************
* Playing the next group of writes on an OS-9 clock tick
*
* A transfer can delay the user process. Clock only needs the records
* already published. Deliver due writes, then let the other drivers run.
*******************************************************************************
; System IRQ, U = driver data. D/X/Y scratch. Restore incoming masks,
; return carry clear to acknowledge our packet. Each pass handles at most
; Budget records in file order. Held writes stay at the head until retry.
; No parsing, memory allocation, sleeping or system calls in this routine.
; For example, 86 simultaneous writes take four passes of 22, 22,
; 22 and 20 records. Keep this work bounded
; so the keyboard and disk drivers also get their turn. In the earlier
; HD6309 MAME test at 1.78 MHz, the longest OPL pass took
; 2.868 ms. A separate last group of 21 writes plus mute took 3.329 ms.
; End and starvation add one fixed mute sequence before we return.
IRQ   lda #$80
      sta Packet+Vi.Stat,U
      lda State,U
      cmpa #CCT_Running
      lbne OK
      pshs CC
      orcc #$50
      ldd Tick,U
      addd #1
      std Tick,U
      ; One shift per callback, regardless of the number of records.
      ; Both 2 and 3 shift to 1. One more shift clears the flag.
      lsr Extended,U        ; 2 or 3 becomes 1 for one pass, then 0
      clr Limit,U           ; no record accepted yet in this pass
      ldx NextEvent,U
Next  cmpx CacheLimit,U
      blo CheckTime
      tst Count,U
      lbeq Starved
      lbsr Copy

*******************************************************************************
* Catching up without losing the space between notes
*
* Suppose a long burst leaves a key-on due at tick 10 and a key-off at
* tick 14. At tick 14 both are due. Sending both now can silence the
* note in less than a millisecond. Send the oldest writes first and
* leave the recent ones for the next pass. Never change their order.
*******************************************************************************
; Inside IRQ, same masks and 22-record bound. X points at the next
; record, U at driver data. D and flags scratch. Limit starts at zero.
; Save the first due deadline in FirstTick and the first deadline we
; will hold back in Cutoff. Only this pass uses those two words.
; Subtract before testing the sign so $FFFF to $0000 still works.
; The reader inserts CCT_Gap during long rests to bound the difference.
CheckTime
      ldd ,X
      tst Limit,U
      beq CheckClock
      subd Cutoff,U
      bmi Due               ; still inside this pass
      ldd ,X
CheckClock
      ; Only at startup, keep the first wait if instrument setup has
      ; already used it all. AtStart stays clear when Tick wraps.
      tst AtStart,U
      beq Compare
      ldd ,X
      beq SetCutoff
      clr AtStart,U
      cmpd Tick,U
      blo Later
Compare
      subd Tick,U
      beq ReadyNow
      bpl Later             ; future record, use the normal countdown
ReadyNow
      tst Limit,U
      bne Space
      tsta                  ; only zero has A = 0 now. Late values are negative
      beq OnTime
      ; D is negative. $FFFD through $FFFF mean one to three ticks
      ; late. Allow the oldest deadline and its neighbour together.
      cmpd #-3
      bhs NearDeadline
      ; Further behind, allow all but the two most recent ticks.
      ; Otherwise a succession of full bursts can slow the whole song.
      ldd Tick,U
      subd #1               ; tick 14 holds back 13 and 14
      bra StoreCutoff
NearDeadline
      ldd ,X
      addd #1               ; allow one tick of catch-up
      bra SetCutoff
OnTime
      ldd ,X
SetCutoff
      addd #1               ; first tick beyond the allowed writes
StoreCutoff
      std Cutoff,U
      ldd ,X
      std FirstTick,U
      lda #Budget
      sta Limit,U
Due
      ; In cct.d the four chip operations precede all markers. Test
      ; once for a write, the common case in a burst of OPL commands.
      lda 2,X
      cmpa #CCT_End
      blo PlayNote
      beq Complete
      lbra Marker
PlayNote
      lbsr WriteChip
Advance
      leax CCT_Record,X
CountRecord
      dec Limit,U
      bne Next

      bra SaveEvent

*******************************************************************************
* Giving a late note some of its length back
*
* In the example above, retrying at tick 15 gives the note one tick.
* Ask Clock to come back at tick 17 instead. If we are already at
* tick 15, wait only two ticks. The rest of the song still uses its
* original deadlines. Waiting the full gap can delay the next attack.
*******************************************************************************
; Still inside IRQ. X = first held record, U = our data. Preserve both.
; D and flags scratch. No loop or system call. SaveEvent leaves X at
; the head and exits through IRQDone, which restores CC before CLRB.
; Use deadline spacing for all chips, without decoding register bits.
; Future records take Later. A full 22-record pass exits at Advance.
;
; For a due record at or beyond Cutoff, its deadline is either Tick
; or Tick-1. Measure from the first deadline served in this pass.
; The differences still work when the 16-bit clock rolls through zero.
; A second extended wait can prolong another channel while delaying
; the next attack. After a two- or three-tick retry, allow only the
; normal one-tick retry on this pass. IRQ ages Extended once on entry,
; including passes that fill the budget or encounter a future record.
; After waiting from 14 to 17, retry a second held write
; at 18. Waiting until 19 would also delay every channel behind it.
Space tst Extended,U
      bne SaveEvent
      ldd ,X
      subd FirstTick,U
      subd #3
      blo SaveEvent         ; short gap, keep Clock's one-tick reload
      beq WaitTwo           ; three ticks apart, give it two (D = 0)
      ldd ,X                ; four or more apart, allow up to three
      subd Tick,U           ; subtract a tick if already one late
      addd #1               ; D = 0 if late, 1 if due now
WaitTwo
      addb #2               ; D is 0 or 1, so B cannot carry
      stb Extended,U        ; only extra retries set this, never Later
      std Packet+Vi.Cnt,U
      addd Tick,U           ; advance by elapsed ticks, never reset to X
      bra Seed

; Clock decrements our own countdown each tick. If the next write is
; five ticks away, ask for one callback then. New events can only go
; behind it. Seed Tick one short because IRQ increments it on entry.
Later std Packet+Vi.Cnt,U
      ldd ,X
Seed  subd #1
      std Tick,U
SaveEvent
      stx NextEvent,U
      bra IRQDone
Starved
      lda #CCT_Empty
      bra Silence
Complete
      lda #CCT_Done
Silence
      sta State,U
      lbsr Mute
IRQDone
      puls CC
      clrb
      rts
; IRQ, with the same masks and budget. A = operation, X = due record.
; Finish is tied to the first loop the listener reaches after F.
; Later published passes stay in the queue until normal cleanup.
Marker
      cmpa #CCT_Loop
      bne CheckSlice
      tst FinishPass,U
      lbne Complete
      lbra Advance
CheckSlice
      cmpa #CCT_Slice
      lbne Advance             ; ordinary long rest
; A slice has its own deadline. Discard padding in the cache and
; the unread part of this block. Copy already released the block
; if the marker was in its final eight records (Cursor = Window).
; Charge one record to the same IRQ budget as a gap or chip write.
      ldx Cursor,U
      cmpx #Window
      beq SliceDone
      lbsr ReleaseHead
SliceDone
      ldx CacheLimit,U
      lbra CountRecord

*******************************************************************************
* Reading ahead inside the driver
*
* Mapping every pair separately held the CPU for 4.19 ms in a burst.
* Fetch eight records at once. Exactly 200 such groups fit in a block.
* End and Slice stop us before any padding in the last group.
*******************************************************************************
; IRQ only, masks already set. X returns the first record, Y the limit,
; D scratch, U preserved. Follow F$Move. Save the system DAT byte for
; slot 5 and restore it before touching the stack, which may be there.
; Init checked the location of this code and its data before registration.
; Two five-byte records make five words. Copy those together so we
; check the end of the cache four times instead of twenty. This saves
; time with interrupts masked without mapping more data per visit.
; Slot 5 was borrowed for 184 us instead of 273 us in HD6309 MAME.
; Keep eight records per visit and restore the slot before any call.
Copy  ldx >D.SysDAT
      lda 11,X
      sta SystemBlock,U
      leax Blocks,U
      ldb Head,U
      ldb B,X
      ldx Cursor,U
      leay Cache,U
Mapped
      stb >$FFA5
CopyPair
      ldd ,X++
      std ,Y++
      ldd ,X++
      std ,Y++
      ldd ,X++
      std ,Y++
      ldd ,X++
      std ,Y++
      ldd ,X++
      std ,Y++
      cmpy CacheLimit,U
      blo CopyPair
      lda SystemBlock,U
      sta >$FFA5
Restored
      cmpx #Window+CCT_Bytes
      blo SaveCursor
; Copy falls through after the final group. A timed Slice can
; enter here early. Return X at Cache, just as after a normal copy.
ReleaseHead
      ldx #Window
      dec Count,U           ; the final eight are safe in our private copy
      inc Head,U
      lda Head,U
      cmpa #Banks
      blo SaveCursor
      clr Head,U
SaveCursor
      stx Cursor,U
      leax Cache,U
      rts

*******************************************************************************
* One chip write, one slot selection
*
* A floppy may need the MPI between notes. Read the current slot on
* every transaction. Preserve the high nibble and restore the whole
* byte after the data write. LBRN gives the ports time to settle.
*******************************************************************************
; SelectSlot saves the live MPI selection in B. X points to
; the current record. Only D and flags change. IRQ/FIRQ already masked.
SelectSlot
      ldb >mpi_reg
      tfr B,A
      anda #$F0
      ora Slot,U
      sta >mpi_reg
      rts
; Prepare already checked Chip. Both OPL banks share one device,
; so test for it first and use the record to choose the bank.
; IRQ only. X points to the record, U to our data. Save the live slot
; in B through the port writes. Restore it before returning. D and
; flags change. OPL also uses Y. X, U and interrupt masks survive.
WriteChip
      bsr SelectSlot
      lda Chip,U
      cmpa #CCT_OPL0
      bne WriteCart
      ldy #ymf_rsel_0
      lda 2,X
      cmpa #CCT_OPL1
      bne OPLPort
      leay 2,Y
; Both pitches returned on the physical Mega Mini with these delays.
; In MAME the address-to-data gap rose from 7.82 to 11.17 us.
; Keep both delay pairs. The IRQ already treats Y as scratch.
; X still addresses our private record, B holds the live MPI byte.
; IRQ masks stay set for the extra cycles. Still at most 22 records
; per pass. Restore the slot after every pair, even during a burst.
OPLPort
      lda 3,X
      sta ,Y
      lbrn OPLPort
      lbrn OPLPort
      lda 4,X
      sta 1,Y
      lbrn OPLPort
      lbrn OPLPort
      stb >mpi_reg
      rts
WriteCart
      cmpa #CCT_GMC
      beq WriteGMC
WritePSG
      lda 3,X
      sta >psg_ym_reg_select
      lbrn WriteChip
      lda 4,X
      sta >psg_ym_data_port
      bra Restore
WriteGMC
      lda 4,X
      sta >gmc_register
      lbrn WriteChip
Restore
      lbrn WriteChip
      stb >mpi_reg
      rts

*******************************************************************************
* Returning the sound hardware
*
* End of song, an empty queue, BREAK and Shutdown all lead here.
* Finish at the last deadline even if the user process is still asleep.
*******************************************************************************
; Stop also handles BREAK and Close. Silence once before restoring the
; hardware. U = driver storage. D/X/flags scratch. No blocking operation.
Stop  pshs CC
      orcc #$50
      lda State,U
      beq Stopped
      cmpa #CCT_Done
      bhs Reset
      bsr Mute
Reset clr State,U
Stopped
      puls CC
      clrb
      rts
Mute  bsr SelectSlot
      pshs B
      lda Chip,U
      cmpa #CCT_PSG
      beq QuietPSG
      cmpa #CCT_GMC
      beq QuietGMC
      bsr OPL_ALL_SOUND_OFF
      bra RestoreRoute
QuietGMC
      lbsr SN76489_ALL_SOUND_OFF
      bra RestoreRoute
QuietPSG
      lda #7
      sta >psg_ym_reg_select
      lbrn QuietPSG
      lda >psg_ym_data_port
      ora #$3F
      sta >psg_ym_data_port
      lda OldControl,U
      sta >psg_control_reg
RestoreRoute
      tst OldRoute,U
      bmi RestorePIA
      lda ,S                   ; live MPI byte saved by Mute
      bsr ReadRoute
      cmpb Slot,U
      bne RestorePIA           ; another client has chosen a new source
      ora OldRoute,U
      sta >mmmpi_extended_reg
RestorePIA
      puls B
      stb >mpi_reg
      lda >$FF23
      anda #$F7
      ora OldPIA,U
      sta >$FF23
      rts

; On the Mega Mini, slot 16's $FF42 also controls the timer and IRQ
; system (bits 6 and 7). Read those bits again at mute. They may have
; changed during the song. Only the low three bits belong to audio.
; System or IRQ, both masks set. A = live MPI byte saved by the caller.
; Return A = other features, B = current audio source. Flags scratch.
; Leave slot 16 selected for one optional write. Both callers restore
; the saved MPI byte before releasing the masks. No waits or OS calls.
ReadRoute
      ora #$0F
      sta >mpi_reg
      lbrn ReadRoute
      lda >mmmpi_extended_reg
      tfr A,B
      anda #$F8
      andb #7
      rts

; Todd Wallace's key-off sequence from Ed Snider. First set the release
; rate on both banks, then silence nine channels on each. The fixed
; register counts bound this work even on an interrupted track.
OPL_ALL_SOUND_OFF
      ; shut off the various operators, channels, sustain, etc
      ; HUGE THANKS TO ED SNIDER FOR PROVIDNG ME WITH THIS METHOD
      lda   #$05
      ldb   #%00000001              ; set ymf-262 top opl3 compatibility
      sta   >ymf_rsel_1  ; OPL3 MODE BIT ONLY EXISTS IN THIS SECOND SET OF REGISTERS
      lbrn  OPL_ALL_SOUND_OFF
      stb   >ymf_data_1  ; OPL3 MODE BIT ONLY EXISTS IN THIS SECOND SET OF REGISTERS
      lbrn  OPL_ALL_SOUND_OFF

      ; make sure all channels 2 op
      lda   #$04                    ; connection sel
      clrb
      sta   >ymf_rsel_1
      lbrn  OPL_ALL_SOUND_OFF
      stb   >ymf_data_1
      lbrn  OPL_ALL_SOUND_OFF

      ; set sustain/release levels prioer to key off
      leax  sustainRelease,PCR
      ldb   #18
      stb   Limit,U
      ldb   #$0F
OPL_ALL_SOUND_OFF_RESET_1_NEXT
      lda   ,X+
      sta   >ymf_rsel_0
      lbrn  OPL_ALL_SOUND_OFF
      stb   >ymf_data_0
      lbrn  OPL_ALL_SOUND_OFF
      sta   >ymf_rsel_1
      lbrn  OPL_ALL_SOUND_OFF
      stb   >ymf_data_1
      dec   Limit,U
      bne   OPL_ALL_SOUND_OFF_RESET_1_NEXT

      ; key off on all channels
      lda   #$B0
      ldb   #9
      stb   Limit,U
      clrb
OPL_ALL_SOUND_OFF_RESET_2_NEXT
      sta   >ymf_rsel_0
      lbrn  OPL_ALL_SOUND_OFF
      stb   >ymf_data_0
      lbrn  OPL_ALL_SOUND_OFF
      sta   >ymf_rsel_1
      lbrn  OPL_ALL_SOUND_OFF
      stb   >ymf_data_1
      lbrn  OPL_ALL_SOUND_OFF
      inca
      dec   Limit,U
      bne   OPL_ALL_SOUND_OFF_RESET_2_NEXT

      rts
sustainRelease          FCB   $80,$83,$81,$84,$82,$85,$88,$8B,$89,$8C,$8A,$8D,$90,$93,$91,$94,$92,$95

; Silence the four GMC voices. Keep B for the caller's slot restore.
SN76489_ALL_SOUND_OFF
      lda #$9F
      sta >gmc_register
      lbrn SN76489_ALL_SOUND_OFF
      lbrn SN76489_ALL_SOUND_OFF
      lda #$BF
      sta >gmc_register
      lbrn SN76489_ALL_SOUND_OFF
      lbrn SN76489_ALL_SOUND_OFF
      lda #$DF
      sta >gmc_register
      lbrn SN76489_ALL_SOUND_OFF
      lbrn SN76489_ALL_SOUND_OFF
      lda #$FF
      sta >gmc_register
      lbrn SN76489_ALL_SOUND_OFF
      rts
*******************************************************************************
* System state only. Never allocate or release RAM on a clock interrupt.
* Death of the decoder must leave enough information to stop the chip
* and return every block without reading the vanished process image.
*******************************************************************************
; System state. Allocate and record in the same call. If the
; decoder dies before storing D in vgmBlockMap, Close can still
; find the block. Y = caller frame, U = storage. D/X/Y scratch.
; Return the F$AllRAM result in saved D or carry/B on error.
SongBlock
      ldb #1
      os9 F$AllRAM
      bcs SongExit
      std R$D,Y
      bsr SongBit
      ora ,X
      sta ,X
      clrb
SongExit
      rts
; B = physical block. Return X = byte and A = bit. For example
; block 19 is byte 2, mask $08. B and Y scratch.
SongBit
      leax SongBits,U
      tfr B,A
      lsrb
      lsrb
      lsrb
      abx
      anda #7
      leay Masks,PCR
      lda A,Y
      rts
Masks fcb 1,2,4,8,16,32,64,128
; EndSong follows a successful unmap. If a clear fails the player
; leaves both lists intact and exits with its path open. As on a
; forced exit, Shutdown owns every remaining block on last close.
; System state. Walk 32 bytes, visiting bits only in occupied bytes.
; U = storage, D/X/Y scratch. Carry/B return the first OS error.
; Clear a bit only after F$DelRAM succeeds so Shutdown can retry.
EndSong
FreeSong
      leax SongBits,U
      clrb                    ; first block in this byte
NextByte
      tst ,X
      beq EmptyByte
      leay Masks,PCR
NextBit
      lda ,Y+
      bita ,X
      beq SkipBit
      pshs D,X
      clra
      tfr D,X
      ldb #1
      os9 F$DelRAM
      bcs FreeError
      puls D,X
      coma
      anda ,X
      sta ,X
SkipBit
      incb
      bitb #7
      bne NextBit
      bra AdvanceByte
EmptyByte
      addb #8
AdvanceByte
      leax 1,X
      tstb                    ; wraps after block 255
      bne NextByte
      clrb
      rts
FreeError
      leas 4,S
      rts
      ifgt MemSize-256
      error Storage exceeds one page
      endc
      ifne AtStart-Extended-1
      error Start requires adjacent Extended and AtStart bytes
      endc
      emod
End   equ *
