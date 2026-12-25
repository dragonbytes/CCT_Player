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
