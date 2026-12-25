; cctsound loads as a group. Its first module holds the group until
; IOMan links CCTMan, CCTOut and cctq during the player's I$Open.
CCT_LoadTag    equ   $FF4C    ; private F$Fork prefix, followed by CR
CCT_LoadDone   equ   $82      ; the loader can exit after I$Open
CCT_Transfer   equ   $99      ; permit one direct child to take the path
CCT_SongBlock  equ   $96      ; return D = one new 8 KiB song block
CCT_EndSong    equ   $97      ; return the song after its last unmap

; Three independent uses of a byte
;   I$GetStt and I$SetStt use saved B to choose a request.
;   The clock reads the operation from record byte 2.
;   CCT_Status returns the playback state in the low byte of X.
; Thus $81 can request a block from the driver or select OPL bank 1
; in a record. Only record operations go through the interrupt handler.
;
; One music record, in 6809 byte order
;
; Bytes 0..1 are the deadline, 2 selects the chip or marker, 3..4 are
; register and value (GMC uses byte 4). No process pointers reach IRQ.
; 1,600 records use $1F40 bytes. At $E000 the last 64 bytes would hit I/O.
; CCT_MapLower keeps both song and queue data below the top slot.
CCT_Record     equ   5
CCT_Bytes      equ   1600*CCT_Record
CCT_Borrow     equ   $81      ; returns X = physical block to fill
CCT_Publish    equ   $88      ; X = 1 to start now (end, timed block or resume)
CCT_OPL0       equ   $80
CCT_OPL1       equ   $81
CCT_GMC        equ   $82
CCT_PSG        equ   $83
CCT_End        equ   $84      ; silence at the final deadline
CCT_Gap        equ   $85      ; advance across a long rest without a write
CCT_Slice      equ   $89      ; timed end of a short block, keep playing
CCT_Loop       equ   $8A      ; audible end of one endless pass
CCT_FinishPass equ   $8B      ; owner requests a stop at the next CCT_Loop
CCT_Prepare    equ   $86      ; X = slot:chip, Y = Mega Mini present:PSG clock
CCT_Stop       equ   $87      ; mute without returning any blocks
CCT_Status     equ   $80      ; A = D.Tick, X = count:state, Y = score tick
CCT_Idle       equ   0
CCT_Filling    equ   1
CCT_Running    equ   2
CCT_Done       equ   3
CCT_Empty      equ   4
CCT_MaxGap     equ   4096     ; keep successive ticks within a signed word

; Definitions/equates
mpi_reg           	EQU   $FF7F
ymf_status        	EQU   ymf_rsel_0
ymf_rsel_0        	EQU   $FF50
ymf_data_0        	EQU   $FF51
ymf_rsel_1        	EQU   $FF52
ymf_data_1        	EQU   $FF53
ymf_reset         	EQU   $FF54

mmmpi_extended_reg	EQU 	$FF42

; CoCoPSG Definitions and Equates
psg_mem_bank_0 		EQU 	$FF5A
psg_mem_bank_1  		EQU 	$FF5B
psg_control_reg 		EQU 	$FF5D
psg_ym_reg_select 	EQU 	$FF5E
psg_ym_data_port 		EQU 	$FF5F

; Game Master Cartridge Definitions and Equates
gmc_register 		EQU  	$FF41
