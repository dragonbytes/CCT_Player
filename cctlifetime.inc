*******************************************************************************
* Return to Shell while the last track is still playing
*
* Shell waits for its direct child. For an interactive command that
* child opens /cctq, then forks this same reentrant module.
* The worker opens a second path and takes control of the driver.
* Its files and display are private. The driver's queue survives
* until the worker closes its path, even if the launcher exits first.
* Q S and normal completion let the launcher collect it. Q F ends
* only the launcher. OS-9 clears the worker's parent ID on that exit.
*******************************************************************************
CCT_WorkerTag equ $FF43
CCT_Detach equ $81
CCT_DetachBreak equ $83         ; worker closed stdin with BREAK pending
CCT_Self fcc "cctplay"
      fcb C$CR
; User state, U = data. Does not return. D/X/Y/CC scratch.
; Reuse the empty 540-byte frame for the private prefix and at most
; 255 bytes including CR. F$Fork copies Y bytes from U. X names our
; own module. A returns the child ID. On failure B holds the error
; and the launcher still owns /cctq and all cleanup. The worker
; will open the music file and prepare the chip after handoff.
CCT_Launch
      clr <uiQuiet
      ldx <cmdlinePtr
      leay uiFrame,U
      ldd #CCT_WorkerTag
      std ,Y++
      ldb #255
LaunchCopy
      lda ,X+
      sta ,Y+
      cmpa #C$CR
      beq LaunchReady
      decb
      bne LaunchCopy
      ldb #E$BPNam
      lbra CCT_OPEN_ERROR
LaunchReady
      ; Only this path can authorize the handoff. If F$Fork fails
      ; EXIT_TO_OS9 closes it and the unused permission disappears.
      lda <soundPath
      ldb #CCT_Transfer
      os9 I$SetStt
      lbcs CCT_OPEN_ERROR
      pshs U
      leau uiFrame,U
      pshs U
      tfr Y,D
      subd ,S++
      tfr D,Y
      leax CCT_Self,PCR
      ldd #$1100
      os9 F$Fork
      puls U
      lbcs CCT_OPEN_ERROR
      sta <uiChild
; The loader was collected before this fork. Only the worker can
; now satisfy this wait. A zero PID means a signal interrupted
; F$Wait. Forward cancellation only to our unreaped child. The
; worker normally cleans up before we return B. BREAK can still
; reach the launcher during startup or console handoff. Forward
; the recorded signal, with S$Abort taking precedence. After
; reaping we are the sole player keyboard owner. Check for a quit
; byte even if the worker could not deliver its BREAK notification.
LaunchWait
      tst <abortFlag
      beq LaunchSleep
      clr <abortFlag
      bsr CCT_Forward
LaunchSleep
      os9 F$Wait
      bcs LaunchExit
      cmpa <uiChild
      bne LaunchWait
      clr <uiChild           ; we no longer have an unreaped child
      stb <soundError         ; retain the child's actual exit status
      lbra CCT_LaunchKeys     ; inspect the queue before returning Shell
LaunchExit
      os9 F$Exit

; User state, U = launcher data (also from its signal intercept).
; D/X/Y/CC scratch. The unreaped child keeps its PID until F$Wait.
; Retry a pending signal after a clock tick. F$Sleep with X=1
; only yields to another process. Re-read uiSignal
; each time so BREAK retains precedence. A dead or condemned child
; needs no further signal. On failure return carry to the caller,
; which waits to reap the child and returns its actual exit status.
CCT_Forward
      lda uiChild,U
      ldb uiSignal,U
      os9 F$Send
      bcc ForwardDone
      cmpb #E$USigP
      bne ForwardFailed
      lda uiChild,U
      leax uiFrame,U          ; launcher has no active panel or files
      os9 F$GPrDsc
      bcs ForwardDone
      lda P$State,X
      bita #Dead+Condem
      bne ForwardFailed
      ldx #2                 ; wait for at least one clock tick
      os9 F$Sleep
      bra CCT_Forward
ForwardFailed
      orcc #1
ForwardDone
      rts

; User state, after CCT_PanelEnd restored the cursor. D/X/Y/CC
; scratch, U preserved. Close only our inherited standard paths.
; After stdin closes, no keyboard reads or completion message.
; Music paths and mappings still belong to this process. Reuse the idle frame for
; the 512-byte Level II descriptor. Never send to PID zero (broadcast).
; Until stdin closes, the worker can still handle a pending BREAK.
; After that close the waiting launcher has the keyboard path.
; Report a BREAK received during the close in the detach message.
; A pending signal can delay notification. Make at most four sends,
; waiting for a clock tick between attempts on E$USigP (X=2).
; Never reuse a PID across the retry sleep. If notification fails
; the launcher can still inspect its console after reaping us.
CCT_DetachShell
      inc <uiQuiet
      lda #2
DropConsole
      tst <abortFlag
      bne DetachCancel
      pshs A
      os9 I$Close
      puls A
      deca
      bpl DropConsole
      clr <uiActive
      ldb #4
      pshs B                  ; retry count only, no saved parent PID
DetachTry
      os9 F$ID
      bcs DetachSent
      bsr CCT_ParentPID       ; verify the live parent again after each sleep
      bcs DetachSent
      beq DetachSent
      ldb uiSignal,U
      cmpb #S$Abort
      beq DetachBreak
      ldb #CCT_Detach
      bra DetachSend
DetachBreak
      ldb #CCT_DetachBreak
DetachSend
      os9 F$Send
      bcc DetachSent
      cmpb #E$USigP           ; parent already has a pending signal
      bne DetachSent
      dec ,S
      beq DetachSent
      ldx #2
      os9 F$Sleep             ; wait for a clock tick before choosing the message again
      bra DetachTry
DetachSent
      leas 1,S
      rts
DetachCancel
      clr <uiFinish
      rts

; User state after PanelEnd. A = our PID from F$ID. Read our own
; descriptor into the retired frame. Return the current parent in A,
; zero if orphaned, carry set on error. X,B scratch, U preserved.
CCT_ParentPID
      leax uiFrame,U
      os9 F$GPrDsc
      bcs ParentPIDDone
      lda uiFrame+P$PID,U
ParentPIDDone
      rts

*******************************************************************************
* The loader lives only until IOMan has taken its own links.
*******************************************************************************
; User state, U = player data. Preserve U. D/X/Y scratch. Carry/B
; report fork failure. This is the player's only child at startup.
CCT_LoadSound
      leax soundFile,PCR
      ldd #$1100
      ldy #3
      pshs U
      leau LoadArgs,PCR
      os9 F$Fork
      puls U
      bcs LoadReturn
      sta <loaderPID
LoadReturn
      rts
LoadArgs fdb CCT_LoadTag
      fcb C$CR

; User state. Preserve U. D/X/Y/CC scratch. Send once, even if the
; loader is already dead. F$Wait returns zero on an intervening signal.
; Its status cannot override the saved result of I$Open.
CCT_CollectLoader
      lda <loaderPID
      ldb #CCT_LoadDone
      os9 F$Send
LoadWait
      os9 F$Wait
      bcs LoadReturn
      tsta
      beq LoadWait
      clr <loaderPID
      rts
