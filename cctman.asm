*******************************************************************************
* /cctq carries status calls, never a stream of characters.
*
* SCF would allocate a 256-byte input buffer for each open. On the
* EOU desktop that page can be the difference between DIR and 207.
* This small Level II file manager keeps normal path ownership and
* the kernel's close-on-exit guarantee without that buffer.
*******************************************************************************
H6309 equ 1
      include os9.d
      mod End,Name,FlMgr+Objct,ReEnt,Entry,0
Name  fcs "CCTMan"
      fcb 1
; IOMan indexes three-byte entries beginning at I$Create.
; System state. Y = path descriptor, PD.RGS = saved user registers.
; Return carry/B on error. IOMan restores X/Y/U after dispatch.
Entry lbra Bad
      lbra Open
      lbra Bad               ; MakDir
      lbra Bad               ; ChgDir
      lbra Bad               ; Delete
      lbra Bad               ; Seek
      lbra Bad               ; Read
      lbra Bad               ; Write
      lbra Bad               ; ReadLn
      lbra Bad               ; WritLn
      lbra Status            ; GetStt
      lbra Status            ; SetStt
      lbra Close
Bad   comb
      ldb #E$UnkSvc
      rts
; F$PrsNam reads the user's path in its own task. Consume the
; device component only. There are no files underneath /cctq.
Open  ldu PD.RGS,Y
      ldx R$X,U
      pshs Y
      os9 F$PrsNam
      bcs BadName
      tsta
      bmi Parsed
      tfr Y,X
      os9 F$PrsNam
      bcc BadName
Parsed
      sty R$X,U
      puls Y
      lda #SS.Open
      bra Control
BadName
      puls Y
      comb
      ldb #E$BPNam
      rts

; F$Exit closes each inherited reference too. Only the last
; reference to this path can give up the driver's ownership.
Close tst PD.CNT,Y
      beq Last
      clrb
      rts
Last  lda #SS.Close
; Count three-byte branches from Entry in cctsound.asm, starting at
; zero. Keep open and close out of the user status dispatch so a caller
; cannot impersonate a final close by choosing a status code.
; Driver vector 4 receives manager open/close messages in A.
; Vector 3 handles the player's private status codes in saved B.
; Both get the IOMan device storage in U and path identity in Y.
Control
      ldx PD.DEV,Y
      ldu V$STAT,X
      ldx V$DRIVEX,X
      jmp 12,X
Status
      ldx PD.DEV,Y
      ldu V$STAT,X
      ldx V$DRIVEX,X
      jmp 9,X
      emod
End   equ *
