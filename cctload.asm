; First module in cctsound. F$Fork holds a primary module link
; while the parent opens /cctq. OS-9 releases that link on exit.
; The loader never opens /cctq. Its exit releases only the primary
; link and inherited paths. IOMan owns the open device independently.
; If the parent dies before open, the orphan check bounds our lifetime.
H6309 equ 1
      include os9.d
      include cct.d
      mod End,Name,Prgrm+Objct,ReEnt,CCT_Loader,Storage
      org 0
finished rmb 1
attempts rmb 1
descriptor rmb 512
      rmb 256
Storage equ .
Name  fcs "cctsound"
      fcb 1

; X = F$Fork parameters, U = local data. No music, display or input.
; D/X/Y scratch. Exit immediately if typed as a Shell command.
; Close inherited console references before polling our own descriptor.
CCT_Loader
      ldd ,X
      cmpd #CCT_LoadTag
      bne LoadExitChild
      clr finished,U
      leax LoadSignal,PCR
      os9 F$Icpt
      bcs LoadFailed
      ; A pending signal must never leave the parent waiting forever.
      ; Limit the lifetime even if the completion signal is lost.
      lda #60
      sta attempts,U
      lda #2
LoadClose
      pshs A
      os9 I$Close
      puls A
      deca
      bpl LoadClose
LoadPoll
      tst <finished
      bne LoadExitChild
      os9 F$ID
      bcs LoadSleep
      leax descriptor,U
      os9 F$GPrDsc
      bcs LoadSleep
      tst descriptor+P$PID,U
      beq LoadExitChild
LoadSleep
      ldx #4
      os9 F$Sleep
      dec attempts,U
      bne LoadPoll
LoadExitChild
      clrb
LoadFailed
      os9 F$Exit

; F$Icpt supplies U. Only our parent's normal close request is
; relevant here. Keyboard cancellation belongs to the decoder.
LoadSignal
      cmpb #CCT_LoadDone
      bne LoadIgnore
      stb finished,U
LoadIgnore
      rti
      emod
End   equ *
