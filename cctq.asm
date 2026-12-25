; No byte stream. The CCTMan path supports open, status and close.
; SHARE. allows a worker to open while its launcher is still waiting.
; CCTOut.Open separately decides which one may publish or stop music.
; DT.SCF is the device type byte. Manager names the actual file manager.
H6309 equ 1
      include os9.d
      mod End,Name,Devic+Objct,ReEnt,Manager,Driver
      fcb UPDAT.+SHARE.,$07
      fdb $FF00
      fcb 1,DT.SCF
Manager fcs "CCTMan"
Driver  fcs "CCTOut"
Name    fcs "cctq"
      fcb 1
      emod
End   equ *
