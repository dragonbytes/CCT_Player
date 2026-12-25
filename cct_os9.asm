*********************************************************************************
* Coco ChipTunes Player for OS-9 v1.6
* Written by Todd Wallace (LordDragon)
*
* I had tons of help with this, so thanks everyone on discord for answering 
* my constant questions and being patient with me. In no particular order:
*
* L. Curtis Boyle, William Astle, Deek, Dave Philipsen, and my assembly 
* language mentor, Simon Jonassen.
* 
* Special thanks to Ed Snider for providing me with the details of his CCT file
* format and the technique he uses to turn off the various registers of OPL chip
* when playback is done. If you don't do that, some songs end in a wonky way LOL.
*********************************************************************************

*******************************************************************************
* Reading the multitasking version
*
* Follow one song from START_EXEC to PLAY_VGM_DATA. The three familiar
* command loops still decode the file. They now tell OS-9 what to play
* and when. CCT_WAIT_SAMPLES keeps time in the file. IRQ in cctsound.asm
* delivers the writes even when another process has the CPU.
*******************************************************************************
      include cct.d
CCT_LeadTicks     equ 3*60    ; three nominal NTSC seconds
SamplesPerTick    equ 736     ; 44,100 / 59.92 Hz on an NTSC CoCo 3

cct_block_count   	EQU   vgmDataBuffer+30
cr_lf  			EQU  	$0D0A

STDIN 			EQU   0
STDOUT            	EQU   1
H6309    			set   1

	include 	os9.d
	include 	rbf.d
	include 	scf.d 
	pragma 	cescapes

; Module header setup info 
	MOD 	MODULE_SIZE,moduleName,$11,$80,START_EXEC,data_size

START_MODULE
**************************************************************************************
; -----------------------------------------------------
; Variables 
		org 	0

uRegImage         RMB   2
prevMPI 		RMB 	1
playSlot          RMB   1     ; low nibble for the current chip
soundPath         RMB   1     ; /cctq path, $FF if closed
soundError        RMB   1
songTick          RMB   2     ; completed ticks since track start, modulo 65536
samplesLeft       RMB   2     ; 0 to SamplesPerTick-1
lastEvent         RMB   2     ; deadline of the last record we wrote
queueBase         RMB   2     ; temporary mapping while writing a group
queueNext         RMB   2     ; next record, zero when no queue block is mapped
queueLast         RMB   2     ; leave this record for normal publication
oplCommand        RMB   1     ; exact VGM opcode, including chip bank
oplBank           RMB   1     ; operation byte for repeated writes
oplLimit          RMB   2     ; first Y with fewer than three bytes left
eventValue        RMB   2     ; pending register:value
mpiOPL 		RMB 	1
mpiGMC  		RMB  	1
mpiPSG  		RMB 	1
abortFlag         RMB   1
oplDetectFlag 	RMB  	1
playlistFlag 	RMB 	1
cmdlinePtr  	RMB  	2

vgmBufferEndPtr   RMB   2
vgmBlockCount     RMB   1
vgmBlockMapPtr    RMB   2
mappedBlock       RMB   1     ; physical block in use, 0 when unmapped
mapError          RMB   1     ; OS-9 error while changing playback blocks
playError         RMB   2     ; optional message after mute
mappedBase        RMB   2     ; logical address chosen by F$MapBlk
lastBlockSize     RMB   2     ; actual number of bytes read in the last block
blockCounter      RMB   1
vgmChipType       RMB   1
vgmClockCounter 	RMB 	1
psgClock	  	RMB  	1

songFilePath      RMB   1
playlistFilePath  RMB   1
playlistTotal     RMB   1
playlistCurTrack  RMB   1
playlistPtr 	RMB 	2
playlistByteTotal RMB 	2
filenamePtr       RMB   2

u32Value          RMB   4
u16Value          RMB   2
strNumeric        RMB   16

strCCTdeviceName  RMB   17
strCCTauthorName  RMB   25
strCCTtitleName   RMB   25

; vgm format variables 
vgmVersion        RMB   2
vgmDataOffset     RMB   4
vgmGD3start       RMB   4
vgmBytesLeft      RMB   4
vgmLoopOffset     RMB   4     ; header scratch, then block index and offset
vgmLoopCount      RMB   1
vgmLoopBlockPtr   RMB   2
vgmLoopStart      RMB   2
vgmLoopParam      RMB   1
vgmLoopSamples    RMB   4
vgmCurrentClock 	RMB 	4

loaderPID         rmb 1         ; valid only while opening /cctq
vgmBlockMap       RMB   256
vgmDataBuffer     RMB   256
vgmTotalSamples   RMB   4
loopTick          RMB   2     ; start of the last endless pass
loopFraction      RMB   2     ; samples past loopTick
blockTick         RMB   2     ; score tick at the last publication
quietLoop         RMB   1     ; no register write since the endless jump
loopNeedsWait     RMB   1     ; set on an endless jump until music time advances
vgmSongLengthMins RMB   1
vgmSongLengthSecs RMB   1

; gd3 tag variables 
gd3TagFlag        RMB   1
gd3TagSize        RMB   4
; Each displayed field includes room for CR, LF and NUL.
GD3_Text          equ   32
GD3_Date          equ   16
gd3TagTrackName   RMB   GD3_Text
gd3TagGameName    RMB   GD3_Text
gd3TagSystemName  RMB   GD3_Text
gd3TagAuthorName  RMB   GD3_Text
gd3TagReleaseDate RMB   GD3_Date
gd3TagMadeByName  RMB   GD3_Text
gd3TagNotes       RMB   GD3_Text

; PRINT_VGM_CLOCK needs the prefix, up to 4,294,967,295 with commas,
; " Hz" plus CR/LF and the final NUL. The next byte starts the M3U.
stringBuffer      RMB   14+13+5+1

playlistBuffer    RMB   1024 
playlist_buffer_sz EQU 	.-playlistBuffer

      rmb 1                    ; terminator for an exactly full M3U
      rmb 256                  ; stack headroom for nested user calls
; End of Variables
; -----------------------------------------------------
data_size         EQU   .

; -----------------------------------------------------
; Constants
moduleName              FCS 	"cctplay"
strProgInfo             FCN   "\r\nCoCo ChipTunes Player v1.6\r\nWritten By Todd Wallace (LordDragon)\r\n\n"
strThanksMsg            FCN   "\r\nSpecial thanks to Ed Snider, L. Curtis Boyle, William Astle, Deek,\r\nand everyone else on Discord for all your help.\r\n"

; Error messages 
strErrorFile            FCN 	"Cannot open file.\r\n"
strErrorRam             FCN   "\r\nError: Not enough free RAM for that file. Aborted.\r\n"
strErrorRead            FCN   "Cannot read file.\r\n"
strErrorParams          FCN   "Error: Invalid parameter. Type \x22cctplay\x22 for help.\r\n"
strErrorNoWait          FCN   "\r\nError: Endless VGM loop has no wait. Exiting.\r\n"
strErrorSuddenEnd       FCN   "\r\nError: Song data ended unexpectedly. Incomplete file? Exiting.\r\n"
strErrorUnknown         FCN   "\r\nError: Something weird has happened, probably a bug. Sorry about that. Aborting.\r\n"
strErrorNoFilename      FCN   "Error: No filename specified. Type \x22cctplay\x22 for help.\r\n"
strErrorFileInvalid     FCN   "Error: Unrecognized file format. File must be a VGM, CCT, or M3U playlist.\r\n"
strErrorVGMchips        FCN   "Error: This VGM file requires an unsupported sound chip. Aborted.\r\n"
strErrorOPLmissing      FCN   "\r\n\nError: OPL sound chip could not be detected. Do you have a MEGA-mini MPI?\r\nAborted.\r\n"
strErrorPlaylistFull    FCN   "M3U full (255 paths, 1024 bytes)\r\n"
strListName             FCN   "Invalid M3U path\r\n"
strListSpace            FCN   "Whitespace in M3U path\r\n"
strListNul              FCN   "NUL in M3U path\r\n"
strListRead             FCN   "Cannot read M3U\r\n"
strListEmpty            FCN   "No paths in M3U\r\n"
strListLong             FCN   "M3U path too long\r\n"

; VGM format error msgs 
strGD3Error             FCN   "\r\nCannot read the GD3 tag. Check its length and fields.\r\n"
strGD3none              FCN   "No GD3 tag information found.\r\n"
strVGMinvalidVer        FCN   "Unsupported VGM file version or file is corrupt.\r\n"

strLoading              FCN   "\x03\rLoading... "
strPlsEntriesMsg1       FCN   "Playlist has "
strPlsEntriesMsg2       FCN   " entries.\r\n"
strLoadingPLS           FCN   "\x03\rLoading track "
strOf                   FCN   " of "
strDots                 FCN   "... "

; song length strings 
strSongLengthMsg        FCN   "\r\nSong Length:  "
strRepeating            FCN   "Repeating until stopped\r\n"
strSongLengthMins       FCN   " Minutes "
strSongLengthSecs       FCN   " Seconds\r\n"

;strAudioOutput          FCN   "Audio Output:    "
;strAudioExternal        FCN   "MMMPI audio jack only.\r\n"
;strAudioCart            FCN   "Both MMMPI jack and internal CoCo audio.\r\n"

strChipType  		FCN 	"\r\nChip Type:    "
strAY8910  			FCN  	"AY-3-8910"
strYM2149  			FCN 	"YM2149"
strSN76489  		FCN  	"SN76489"
strOPL2  			FCN  	"YM3812 (OPL2)"
strOPL3   			FCN  	"YMF262 (OPL3)"

strOutputDevice  		FCN 	"\r\nCoCo Device:  "
strMMMPI  			FCN  	"MEGA-mini MPI\r\n"
strCocoPSG  		FCN 	"CocoPSG"
strGMC  			FCN 	"Game Master Cartridge @ 4 MHz"
strOutputSlot           FCC   " (MPI Slot "
strSlotDigit            FCN   "?)\r\n"
strVGMclock  		FCN 	"VGM Clock:    "
strHz  			FCN  	" Hz\r\n"
strCocoPSG1mhz 		FCN 	" @ 1 MHz"
strCocoPSG2mhz  		FCN 	" @ 2 MHz"

strCCTdeviceMsg         FCN   "CCT File Info: "
strCCTauthorMsg         FCN   "\r\nAuthor:        "
strCCTtitleMsg          FCN   "\r\nTitle:         "

strPlayingFrozen        FCN   "\r\nPlaying... (Press BREAK to stop)\r\n"
strPlayComplete         FCN   "\x03\rPlayback complete!\r\n"
strPlayAborted          FCN   "\x03\rPlayback aborted.\r\n"

strUsageMsg            	FCC   "Syntax: cctplay [-i] [-psg <slot>] [-gmc <slot>] [-l <0-9 | 'f'>] <filename>\r\n\n"
            		FCC 	"    -i = Display information about supported formats, soundchips, and hardware.\r\n"
            		FCC   "    -l = Set number of times to play looped section for VGMs that use one.\r\n"
				FCC 	"         Valid values are 0 through 9, or 'F' to loop forever. (Default is 1)\r\n"
				FCC 	"  -gmc = Specify an MPI slot for the Game Master Cartridge. (Default is Slot 1)\r\n"
				FCC 	"  -psg = Specify an MPI slot for the CocoPSG. (Default is Slot 2)\r\n\n"
				FCC 	" (Specifying an MPI slot for each device allows you to have them both connected\r\n"
				FCC  	"  at the same time and in the slots you choose. This lets you to do things like\r\n"
				FCC 	"  creating a playlist that mixes music for different supported soundchips. The\r\n"
				FCC 	"  player will then automatically route each track to the appropriate device!)\r\n"
strUsageMsgSz 		EQU 	*-strUsageMsg

strFileTypeInfo  		FCB 	$0C
				FCC   "CoCo ChipTunes Player 1.6 supports the .VGM, .CCT, and .M3U file formats.\r\n\n"
		  		FCC 	"The VGM file format covers a wide range of soundchips, but only a few of them\r\n"
		  		FCC 	"are supported using existing CoCo addons. These include:\r\n\n"
		  		FCC 	"   - YM3812/YMF262 (MEGA-mini MPI)\r\n"
		  		FCC 	"   - YM2149/AY-3-8910 (CocoPSG @ 1 or 2 MHz)\r\n"
		  		FCC 	"   - SN76489 (Game Master Cartridge @ 4 MHz)\r\n\n"
		  		FCC 	"CCT files are CoCo-specific chiptunes designed for Ed Snider's own custom Coco\r\n"
		  		FCC 	"ChipTunes Player for use with his MEGA-mini MPI and CocoPSG hardware.\r\n\n"
                        FCC   "M3U is automatic. Start #EXTM3U then CR, one OS-9 path per CR.\r\n"
                        FCC   "Ordinary names 29, paths 254 bytes. Dot directories follow OS-9.\r\n"
                        FCC   "Use /, no spaces or commas. # at line start is a comment.\r\n\n"
		  		FCC 	"NOTE ON CLOCK SPEEDS: VGM files are often created for hardware with slightly\r\n"
		  		FCC 	"different clock speeds than our CoCo accessories. Notes may sound a bit off-key\r\n"
		  		FCC 	"or play a bit faster or slower than normal. There are various tools online that\r\n"
		  		FCC 	"can attempt to convert these files to match your own hardware's clock speed.\r\n"
strFileTypeInfoSz 	EQU 	*-strFileTypeInfo

strNewLine              FCN   "\r\n"

strPlaylist  		FCC 	"#EXTM3U\r"
strPlaylistSz  		EQU 	*-strPlaylist

soundFile         FCC   "cctsound\r"
soundDevice       FCC   "/cctq\r"
strSoundOpen      FCN   "\r\nCannot start cctsound. Check the execution directory and other players.\r\n"
strMapError       FCN   "\r\nPlayback stopped. Could not map a song block.\r\n"
strUnmapError     FCN   "\r\nPlayback stopped. Could not unmap a memory block.\r\n"
strSoundError     FCN   "\r\nPlayback stopped. Sound request failed.\r\n"

; vgm format constants 
vgmDataOffsetConst      FDB   $0000,$0034       ; VGM data offset
vgmBlockSizeConst       FDB   $0000,$2000       ; 8k block size 
vgmSamplesPerSec        FDB   $0000,44100       ; 32 bit value of samples per second for all vgm files 
vgmLoopHeaderConst      FDB   $0000,$001C       ; this is for looped files and is location of relative offset 
                                                ; for where future loop playback starts 

; gd3 tag constants and strings 
gd3HeaderBytes          FDB   $0000,$000C
gd3TagWordConst         FDB   $0000,$0002
gd3TagOffsetConst       FDB   $0000,$0014

gd3TagTrackLabel        FCN   "Title Name:   "
gd3TagGameLabel         FCN   "Game Name:    "
gd3TagSystemLabel       FCN   "System:       "
gd3TagAuthorLabel       FCN   "Author:       "
gd3TagDateLabel         FCN   "Released:     "
gd3TagMadeByLabel       FCN   "VGM made by:  "
gd3TagNotesLabel        FCN   "Notes:        "

vgmClockMap150andBelow	FCB  	$10,$2C,$30
vgm_clock_map_150_size 	EQU 	*-vgmClockMap150andBelow
			      FCB   $38,$40,$44,$48,$4C,$54,$58,$60,$64,$68,$6C,$70
vgm_clock_map_151_size 	EQU  	*-vgmClockMap150andBelow
          			FCB   $80,$84,$88,$8C,$90,$98,$9C,$A0,$A4,$A8,$AC,$B0,$B4
vgm_clock_map_161_size 	EQU  	*-vgmClockMap150andBelow
          			FCB   $C0,$C4,$C8,$CC,$D0,$D8,$DC,$E0
vgm_clock_map_171_size 	EQU 	*-vgmClockMap150andBelow

psgClockAverage  		FQB 	1500000  		; 1.5 MHz 
psgClock1Const  		FQB  	1000000   		; 1 MHz
psgClock2Const  		FQB 	2000000 		; 2 MHz 
gmcClockConst  		FQB  	4000000   		; 4 MHz

bin32dec1B 			FQB 	1000000000 		; 1 billion decimal 
bin32dec100M 		FQB 	100000000 		; 100 million decimal 
bin32dec10M 		FQB 	10000000 		; 10 million decimal 
bin32dec1M 			FQB 	1000000 		; 1 million decimal 
bin32dec100K 		FQB 	100000 		; 100 thousand decimal 
bin32dec10K 		FQB 	10000 	
; -----------------------------------------------------

START_EXEC
**************************************************************************************
* Program code area 
* RULE #1 - USE U TO REFERENCE ANY CHANGEABLE VARIABLES IN THE DATA AREA.
* RULE #2 - USE PCR TO REFERENCE CONSTANTS SINCE THEY RESIDE WITH EXECUTABLE CODE.
* RULE #3 - NEVER USE JSR FOR CALLING SUBROUTINES. ALWAYS USE BSR OR LBSR INSTEAD.
**************************************************************************************

      stu   <uRegImage        ; save copy of data area pointer in U 
      stx  	<cmdlinePtr 

      lda   #4                ; Mega Mini virtual OPL slot
      sta   <mpiOPL

      ; init some variables
      clra  
      sta  	<abortFlag
      sta   <playlistCurTrack
      sta  	<oplDetectFlag
      sta 	<playlistFlag
      sta   <mappedBlock
      sta   <soundError
      sta   <mapError
      sta   <playError
      sta   <playError+1
      sta   vgmBlockMap,U     ; no blocks to free if the first header read fails
      sta  	<mpiGMC   		; default for GMC cart in slot 1 (0)
      sta 	<psgClock 		; default psg clock setting to 2 MHz
      lda  	#1
      sta 	<mpiPSG  		; default for cocoPSG cart in slot 2 (1)
      lda   #$FF
      sta   <soundPath
      sta   <playlistFilePath
      sta   <songFilePath

      ; set default 1 loop for VGMs that loop 
      lda   #1
      sta   vgmLoopParam,U 

; Install the BREAK intercept before accepting ownership. A signal
; during startup must not leave playback without a handler.
      leax  SIGNAL_HANDLER,PCR
      os9   F$Icpt
      bcc   CCT_InterceptReady
      lbra  UNKNOWN_ERROR_EXIT
CCT_InterceptReady

      ; display program info
      leax  strProgInfo,PCR
      lbsr  PRINT_STR_OS9
CCT_Parse
      ; look for parameters. first restore pointer to command line arguments
      ldx 	<cmdlinePtr
      lda   ,X 
      cmpa  #$0D              ; check if user just wants to see usage info
      lbeq  USAGE_HELP_EXIT    
PARAMS_CHECK_NEXT
      lbsr  SEARCH_PARAMETER_FLAG
      lbcs  PARAMS_NO_MORE
      ; found a parameter of some sort. what is it? 
      lda   ,X 
      lbsr  CONVERT_UPPERCASE
  	cmpa 	#'I'
  	bne  	PARAMS_CHECK_FOR_LOOP
  	lda 	1,X 
  	cmpa 	#C$CR 
  	lbeq 	FILETYPE_HELP_INFO
  	cmpa 	#C$SPAC 
  	lbeq 	FILETYPE_HELP_INFO
  	lbra 	PARAM_ERROR_EXIT

PARAMS_CHECK_FOR_LOOP
      cmpa  #'L'
      bne 	PARAMS_CHECK_SLOTS
      ; Accept one digit or F, with or without a space after -l.
      ; Check for the command terminator before looking past the value.
      leax  1,X
      lbsr  SEARCH_NEXT_NONSPACE
      lda   ,X+
      cmpa  #C$CR
      lbeq  PARAM_ERROR_EXIT
      ; Leave X at the separator for PARAMS_CHECK_NEXT. Otherwise
      ; -l 10 would use 1 and try to open a file named 0.
      ldb   ,X
      cmpb  #C$SPAC
      beq   PARAMS_LOOP_VALUE
      cmpb  #C$CR
      lbne  PARAM_ERROR_EXIT
PARAMS_LOOP_VALUE
      lbsr  CONVERT_UPPERCASE
      cmpa  #'F'
      beq   PARAMS_LOOP_FOREVER
      suba  #'0'
      cmpa  #9                ; unsigned, so bytes below '0' also fail
      lbhi  PARAM_ERROR_EXIT
      sta   vgmLoopParam,U
      lbra  PARAMS_CHECK_NEXT

PARAMS_LOOP_FOREVER
      ora   #$80              ; all three decoders test bit 7 for endless play
      sta   vgmLoopParam,U 
      lbra  PARAMS_CHECK_NEXT

PARAMS_CHECK_SLOTS
 	ldd  	,X
      lbsr 	CONVERT_UPPERCASE_WORD
      cmpd 	#"PS"
      bne  	PARAMS_CHECK_GMC
      ldd 	2,X
      lbsr 	CONVERT_UPPERCASE_WORD
      cmpd  #"G "
      bne 	PARAMS_CHECK_GMC
      ; if here, user wants to set cocopsg slot number  
      leax 	4,X 
      ; make sure slot parameter is properly seperated with a space at the end 
      ldd 	,X++ 
      cmpb 	#C$SPAC 
      lbne 	PARAM_ERROR_EXIT
  	; make sure the next value is between 1 and 4 for each MPI slot
      suba 	#$30  		; convert ascii to value 
      lbeq  PARAM_ERROR_EXIT
      cmpa  #4
      lbhi 	PARAM_ERROR_EXIT
      deca 				; convert 1-4 range to 0-3 range
      sta   <mpiPSG           ; combine with the live MPI selection at each write
      lbra  PARAMS_CHECK_NEXT

PARAMS_CHECK_GMC
	ldd 	,X 
	lbsr 	CONVERT_UPPERCASE_WORD
	cmpd 	#"GM"
	lbne	PARAM_ERROR_EXIT
	ldd 	2,X 
	lbsr 	CONVERT_UPPERCASE_WORD
	cmpd 	#"C "
	lbne 	PARAM_ERROR_EXIT
	; if here, user wants to set GMC slot number    
      leax 	4,X 
      ; make sure slot parameter is properly seperated with a space at the end 
      ldd 	,X++ 
      cmpb 	#C$SPAC 
      lbne 	PARAM_ERROR_EXIT
  	; make sure the next value is between 1 and 4 for each MPI slot
      suba 	#$30  		; convert ascii to value 
      lbeq  PARAM_ERROR_EXIT
      cmpa  #4
      lbhi 	PARAM_ERROR_EXIT
      deca 				; convert 1-4 range to 0-3 range
      sta   <mpiGMC           ; combine with the live MPI selection at each write
      lbra  PARAMS_CHECK_NEXT

PARAMS_NO_MORE
	lda 	,X 
	cmpa 	#C$CR 
	lbeq 	NO_FILENAME_ERROR_EXIT
*******************************************************************************
* Open the sound path before probing
*
* Help and option parsing need no driver. Once we have a file name,
* claim sound first. A second player must never reset a playing chip.
* Keep ownership until the playlist ends or a stop cancels it.
      lbsr  CCT_OPEN_SOUND
      lbcs  CCT_OPEN_ERROR
      pshs  X
CCT_Detect
      lbsr  DETECT_OPL_CHIP
      puls  X
      bcs   INIT_OPL_NOT_FOUND
      inc   <oplDetectFlag
INIT_OPL_NOT_FOUND
	stx  	<filenamePtr
	; open the file specified by the user pointed to by X 
      lda   #READ.
      os9   I$Open 
      lbcs  FILE_ERROR_EXIT
      sta   <songFilePath     ; own the open path even if the header read fails
      ; read the first 256 bytes
      leax 	vgmDataBuffer,U 
      ldy 	#256
      os9 	I$Read 
      lbcs 	READ_ERROR_EXIT
      lbsr  CCT_IsPlaylist
      lbne  VGM_HEADER_ALREADY_LOADED
      ; if here, the specified file IS a playlist
      lda   <songFilePath
      sta   <playlistFilePath
      lda   #$FF              ; only the playlist loader owns this path now
      sta   <songFilePath

      lbsr  LOAD_PLAYLIST_ENTRIES
      bcc   PlaylistReady
      tstb                    ; retain a real I/O failure even on BREAK
      lbne  CCT_FileFailure
      tst   <abortFlag
      lbeq  CCT_FileFailure   ; invalid list, X explains why
      lbra  CCT_LOAD_ERROR
PlaylistReady
      tst   <abortFlag
      lbne  CCT_LOAD_ERROR
      inc  	<playlistFlag

      ; display number of entries  
      leax  strPlsEntriesMsg1,PCR
      lbsr  PRINT_STR_OS9  
      ldb   <playlistTotal
      leax  strNumeric,U 
      lbsr  CONVERT_BYTE_DEC
      lbsr  PRINT_STR_OS9     ; X should already be pointed to start of strNumeric
      leax  strPlsEntriesMsg2,PCR 
      lbsr  PRINT_STR_OS9

      ldx 	<playlistPtr
      bra  	VGM_OPEN_FILE

VGM_OPEN_FILE
      stx   <filenamePtr            ; save the filename pointer for later use 
      ; init the map with 0 to show NO blocks are allocated in the beginning 
      clr   vgmBlockMap,U 

	; open a song file pointed to by X and grab the first 256 bytes to get the header 					*****
      lda   #READ.
      os9   I$Open 
      lbcs  FILE_ERROR_EXIT
      sta   <songFilePath
      ; grab header data 
      leax  vgmDataBuffer,U
      ldy   #256
      os9   I$Read
      lbcs  READ_ERROR_EXIT

VGM_HEADER_ALREADY_LOADED
      cmpy  #4                ; compare only a complete VGM signature
      lblo  INVALID_FILE_ERROR_EXIT
      ; Only a VGM with a loop point can set this count. For CCT, $66
      ; must end the song even if the preceding track had a loop.
      clr   vgmLoopCount,U
      clr   gd3TagFlag,U
      clr   vgmSongLengthMins,U
      clr   vgmSongLengthSecs,U
	lbsr 	PRINT_LOADING_MSG
	; next try and detect what kind of file it is. VGM or CCT (or is it a playlist?)     
      ldd   ,X 
      cmpd  #$5667            ; "Vg"
      lbne  CCT_LOADER
      ldd   2,X 
      cmpd  #$6D20            ; "m "
      lbne  CCT_LOADER

VGM_LOADER
      lda   <songFilePath
      lbsr  CCT_CheckVGM
      lbcs  VGM_ERROR_PRINT_RESULT
      cmpa  #'P'
      beq   VGM_LOADER_PSG
      cmpa  #'G'
      lbne  VGM_LOADER_OPL
      lbsr  GRAB_VGM_CLOCK_VALUE
      ldd   <vgmVersion
      cmpd  #$0150
      blo   VGM_GMC_CLOCK     ; older files print just the clock
	; tell user which soundchip we detected and what hardware it will play on
      leax 	strChipType,PCR 
      lbsr 	PRINT_STR_OS9
      leax 	strSN76489,PCR 
      lbsr 	PRINT_STR_OS9
	leax  strOutputDevice,PCR 
	lbsr  PRINT_STR_OS9
	leax  strGMC,PCR 
	lbsr  PRINT_STR_OS9
      lda   <mpiGMC
      lbsr  CCT_PrintSlot

VGM_GMC_CLOCK
	lbsr 	PRINT_VGM_CLOCK

      lda   #'G'
      lbra  VGM_LOADER_CHIP_SUPPORTED

VGM_LOADER_PSG
      pshs  B                 ; verified variant, not a byte from the music
      lbsr  GRAB_VGM_CLOCK_VALUE
	; assume cocopsg clock of 2mhz to start and set variable accordingly
	clr 	<psgClock  		
	leax 	vgmCurrentClock,U 
	leay  psgClockAverage,PCR 
	lbsr 	COMPARE_32BIT
	bhs 	VGM_LOADER_CHIP_WHICH_AY8910_VARIANT
	; if here, vgm clock is less than 1.5mhz so set cocopsg variable for 1mhz
	lda 	#1
	sta 	<psgClock
VGM_LOADER_CHIP_WHICH_AY8910_VARIANT
      puls  B
      tstb
      beq   VGM_LOADER_CHIP_IS_AY8910
      ; if here, VGM is for YM2149 
      leax 	strChipType,PCR 
      lbsr 	PRINT_STR_OS9
      leax 	strYM2149,PCR 
      lbsr 	PRINT_STR_OS9
      bra  	VGM_LOADER_CHIP_SHOW_DEVICE

VGM_LOADER_CHIP_IS_AY8910
	leax  strChipType,PCR 
	lbsr 	PRINT_STR_OS9
	leax  strAY8910,PCR 
	lbsr  PRINT_STR_OS9
VGM_LOADER_CHIP_SHOW_DEVICE
	leax  strOutputDevice,PCR 
	lbsr  PRINT_STR_OS9
	leax  strCocoPSG,PCR 
	lbsr  PRINT_STR_OS9
	; print to user whether PSG will be using 1 MHz or 2 MHz
	lda 	<psgClock
	beq  	VGM_LOADER_CHIP_PSG_CLOCK_2MHZ
	leax 	strCocoPSG1mhz,PCR
	bra 	VGM_LOADER_CHIP_PSG_PRINT_CLOCK

VGM_LOADER_CHIP_PSG_CLOCK_2MHZ
	leax 	strCocoPSG2mhz,PCR
VGM_LOADER_CHIP_PSG_PRINT_CLOCK
	lbsr 	PRINT_STR_OS9

      lda   <mpiPSG
      lbsr  CCT_PrintSlot

	lbsr 	PRINT_VGM_CLOCK

      lda  	#'P'
      bra   VGM_LOADER_CHIP_SUPPORTED

VGM_LOADER_OPL
      cmpa  #2
      bne   VGM_LOADER_OPL3
      leax  strChipType,PCR
      lbsr  PRINT_STR_OS9
      leax  strOPL2,PCR
      lbsr  PRINT_STR_OS9
      lda   #2
      bra   VGM_LOADER_CHIP_CHECK_MMMPI
VGM_LOADER_OPL3
      leax  strChipType,PCR
      lbsr  PRINT_STR_OS9
      leax  strOPL3,PCR
      lbsr  PRINT_STR_OS9
      lda   #1
VGM_LOADER_CHIP_CHECK_MMMPI
      ; before we continue, make sure MMMPI and OPL chip are actually present 
      ldb  	<oplDetectFlag
      lbeq 	VGM_OPL_NOT_PRESENT
      ; if here, there IS an MMMPI present. tell user the output device we are using 
	leax  strOutputDevice,PCR 
	lbsr  PRINT_STR_OS9
	leax  strMMMPI,PCR 
	lbsr  PRINT_STR_OS9 
VGM_LOADER_CHIP_SUPPORTED
      sta   <vgmChipType

      leax  vgmDataBuffer,U

      ; grab total number of samples in song track starting at $18 offset 
      lda   $1B,X 
      ldb   $1A,X 
      std   vgmTotalSamples,U 
      lda   $19,X 
      ldb   $18,X 
      std   vgmTotalSamples+2,U 

      ; grab the relative offset of loop point if any 
      leax  vgmDataBuffer+$1C,U 
      lbsr  CHECK_FOR_32BIT_ZERO
      beq   VGM_LOADER_LOOP_NONE
      ; The shared check has already made the offset relative to
      ; the music. Only the loader changes the live repeat position.
      ldd   <vgmLoopOffset
      leay  vgmBlockMap,U
      leay  D,Y
      sty   vgmLoopBlockPtr,U
      ldd   <vgmLoopOffset+2
      std   vgmLoopStart,U
      ; now grab the total number of samples for loop section 
      lda   7,X 
      ldb   6,X 
      std   vgmLoopSamples,U 
      lda   5,X 
      ldb   4,X 
      std   vgmLoopSamples+2,U 
      ; Only a real loop point activates -l. A negative count is a flag,
      ; not 198 extra passes. Leave the cleared time fields alone for F.
      lda   vgmLoopParam,U 
      sta   vgmLoopCount,U
      bmi   VGM_LOADER_TAGS
      beq   VGM_LOADER_LOOP_NONE
      ; now use a loop based on number of playback loops requested (default is 1) to add to total song length calc 
      leax  vgmTotalSamples,U 
      leay  vgmLoopSamples,U 
VGM_LOADER_LOOP_ADD_MORE_SAMPLES
      lbsr  ADD_32BIT
      deca 
      bne   VGM_LOADER_LOOP_ADD_MORE_SAMPLES
VGM_LOADER_LOOP_NONE
      ; now calculate song length taking into account possible extra time from loops
      leax  vgmTotalSamples,U 
      lbsr  CALCULATE_SONG_LENGTH

VGM_LOADER_TAGS
      ; The header check already calculated the music length and tag
      ; position. Only the loader reads the tag or changes gd3TagFlag.
      leax  vgmGD3start,U
      lbsr  CHECK_FOR_32BIT_ZERO
      beq   VGM_LOADER_GET_BLOCKS
      inc   gd3TagFlag,U
      ; seek to that location 
      ldx   <vgmGD3start 
      ldu   <vgmGD3start+2 
      lda   <songFilePath
      os9   I$Seek
      lbcs  READ_ERROR_EXIT
      ldu   <uRegImage

      lbsr  EXTRACT_GD3_TAG_INFO
      lbcs  CCT_TagError

*******************************************************************************
* Loading a track without owning the address space
*
* OS-9 can switch applications while I$Read waits for the disk. Keep
* physical block numbers for the whole song, but borrow a logical
* address only for each read. CCT files use the same CCT_READ_BLOCK.
*******************************************************************************
VGM_LOADER_GET_BLOCKS
      ; first seek file pointer to start of VGM raw command data
      lda   <songFilePath
      ldx   <vgmDataOffset 
      ldu   <vgmDataOffset+2 
      os9   I$Seek
      lbcs  READ_ERROR_EXIT
      ldu   <uRegImage

      leax  vgmBlockMap,U
      stx   <vgmBlockMapPtr
VGM_LOADER_NEXT_BLOCK 
      ldu   <uRegImage
      leax  vgmBytesLeft,U 
      leay  vgmBlockSizeConst,PCR 
      lbsr  SUBTRACT_32BIT
      bcs   VGM_LOADER_LAST_BLOCK
      beq   VGM_LOADER_LAST_BLOCK

      ldy   #$2000            ; read 8k
      lbsr  CCT_READ_BLOCK
      cmpy  #$2000
      bne   CCT_SHORT_VGM
      bra   VGM_LOADER_NEXT_BLOCK

VGM_LOADER_LAST_BLOCK
      lbsr  ADD_32BIT         ; since we rolled over, add to get back remainder
      ldy   vgmBytesLeft+2,U  ; remaining byte count, at most 8k
      beq   CCT_SHORT_VGM
      lbsr  CCT_READ_BLOCK
      cmpy  vgmBytesLeft+2,U
      beq   VGM_LOADER_DONE
CCT_SHORT_VGM
      ldb   #E$EOF            ; do not play unread bytes from a truncated VGM
      lbra  READ_ERROR_EXIT

VGM_LOADER_DONE
      ; close the song file path since we are done with it now
      lda  	<songFilePath
      os9  	I$Close 
      lda   #$FF
      sta   <songFilePath

      lbsr  GD3_PRINT_TAG           ; print out the tag info to screen 

      leax  strSongLengthMsg,PCR
      lbsr  PRINT_STR_OS9
      tst   vgmLoopCount,U    ; use the track's count, not the command-line default
      bpl   VGM_PRINT_DURATION
      leax  strRepeating,PCR
      lbsr  PRINT_STR_OS9
      lbra  PLAY_VGM_DATA
VGM_PRINT_DURATION
      ; convert/print minutes value 
      ldb   vgmSongLengthMins,U 
      leax  strNumeric,U
      lbsr  CONVERT_BYTE_DEC
      lbsr  PRINT_STR_OS9
      leax  strSongLengthMins,PCR 
      lbsr  PRINT_STR_OS9
      ; convert/print minutes value 
      ldb   vgmSongLengthSecs,U 
      leax  strNumeric,U
      lbsr  CONVERT_BYTE_DEC
      lbsr  PRINT_STR_OS9
      leax  strSongLengthSecs,PCR 
      lbsr  PRINT_STR_OS9

      lbra  PLAY_VGM_DATA

VGM_OPL_NOT_PRESENT
      leax  strErrorOPLmissing,PCR
      clrb                    ; no OS-9 error for missing hardware
VGM_ERROR_PRINT_RESULT
      lbra  CCT_FileFailure

*******************************************************************************
* Validate a VGM before committing to the song
*
* User state. A = open path, Y = bytes read into vgmDataBuffer.
* The caller has checked "Vgm " and owns the path. SS.Size may block.
* Return carry clear with A = 'G', 'P', 2 (OPL2) or 1 (OPL3),
* X = clock field, B = variant for PSG. On failure carry set, X =
* message and B = OS-9 error or zero for an invalid header.
* Preserve U. D,Y and flags otherwise scratch.
*
* These offsets, counts and math temporaries are loader scratch. Once
* loaded, the decoder uses the block map and saved loop position.
* No printing or chip I/O here.
*******************************************************************************
VGM_MinHeader equ 64
VGM_HeaderSize equ u16Value    ; usable bytes in this read, before music
CCT_CheckVGM
      cmpy  #VGM_MinHeader
      lblo  VGM_BadRange
      sty   <VGM_HeaderSize
      ; Use the actual file length, even if the header claims more.
      ; SS.Size returns X:U. Restore our data pointer on either exit.
      pshs  U
      ldb   #SS.Size
      os9   I$GetStt
      lbcs  VGM_SizeError     ; TFR U,D would overwrite the error in B
      tfr   U,D
      puls  U
      stx   <vgmBytesLeft
      std   <vgmBytesLeft+2

      ldb   vgmDataBuffer+8,U
      lda   vgmDataBuffer+9,U
      std   <vgmVersion
      cmpd  #$0150
      blo   VGM_DefaultStart
      leax  vgmDataBuffer+$34,U
      lbsr  CHECK_FOR_32BIT_ZERO
      beq   VGM_DefaultStart  ; zero also means music starts at $40
      leay  vgmDataOffset,U
      lbsr  CCT_VGMOffset
      leay  vgmDataOffsetConst,PCR
      lbsr  ADD_32BIT
      bcs   VGM_BadRange
      ldd   <vgmDataOffset
      bne   VGM_CheckTag      ; above 64 KiB, the read limits the header
      ldd   <vgmDataOffset+2
      cmpd  #VGM_MinHeader
      blo   VGM_BadRange
      cmpd  <VGM_HeaderSize
      bhs   VGM_CheckTag
      bra   VGM_LimitHeader
VGM_DefaultStart
      ldd   #0
      std   <vgmDataOffset
      ldd   #VGM_MinHeader
      std   <vgmDataOffset+2
VGM_LimitHeader
      std   <VGM_HeaderSize

VGM_CheckTag
      ; A GD3 tag ends the music. Its own 12-byte header must fit.
      leax  vgmDataBuffer+$14,U
      leay  vgmGD3start,U
      bsr   CCT_VGMOffset
      lbsr  CHECK_FOR_32BIT_ZERO
      beq   VGM_MusicSize
      leay  gd3TagOffsetConst,PCR
      lbsr  ADD_32BIT
      bcs   VGM_BadRange
      leax  vgmBytesLeft,U
      leay  vgmGD3start,U
      lbsr  SUBTRACT_32BIT    ; file size minus tag start
      bcs   VGM_BadRange
      ; Save the maximum payload before reusing X's count for music.
      ; The tag's own length excludes its 12-byte header.
      pshs  Y
      leay  gd3HeaderBytes,PCR
      lbsr  SUBTRACT_32BIT
      puls  Y
      bcs   VGM_BadRange
      ldd   ,X
      std   gd3TagSize,U
      ldd   2,X
      std   gd3TagSize+2,U
      ldd   ,Y
      std   ,X
      ldd   2,Y
      std   2,X
VGM_MusicSize
      ; Both EOF and GD3 are exclusive. A start at the end leaves
      ; no command to read. A start beyond it would wrap the count.
      leax  vgmBytesLeft,U
      leay  vgmDataOffset,U
      lbsr  SUBTRACT_32BIT
      bhi   VGM_CheckLoop
VGM_BadRange
      leax  strErrorFileInvalid,PCR
      clrb
      orcc  #1
      rts
VGM_SizeError
      puls  U                 ; PULS and LEAX preserve the failing carry
      leax  strErrorRead,PCR
      rts

; X = little-endian file field, Y = four-byte destination. Return
; X pointing at the native value for Todd's 32-bit arithmetic.
CCT_VGMOffset
      lda   3,X
      ldb   2,X
      std   ,Y
      lda   1,X
      ldb   ,X
      std   2,Y
      tfr   Y,X
      rts

; A zero field means no loop. Otherwise $1C is the origin. Keep
; the checked target relative to the music so its first byte is
; legal and the first GD3 byte (or EOF) is already out of range.
VGM_CheckLoop
      leax  vgmDataBuffer+$1C,U
      leay  vgmLoopOffset,U
      bsr   CCT_VGMOffset
      lbsr  CHECK_FOR_32BIT_ZERO
      beq   VGM_CheckClocks
      leay  vgmLoopHeaderConst,PCR
      lbsr  ADD_32BIT
      bcs   VGM_BadRange
      leay  vgmDataOffset,U
      lbsr  SUBTRACT_32BIT
      bcs   VGM_BadRange
      leay  vgmBytesLeft,U
      lbsr  COMPARE_32BIT
      bhs   VGM_BadRange
      lbsr  VGM_CALC_BLOCK_FROM_OFFSET
      bcs   VGM_BadRange

; Keep the version-specific unsupported-clock table and the original
; chip priority. Y stays at the buffer base. Bound every lookup,
; including the clocks of the chips we can play.
VGM_CheckClocks
      ldd   <vgmVersion
      cmpd  #$0150
      bhi   VGM_LOADER_CHECK_ABOVE_VERSION_150
      ldb   #vgm_clock_map_150_size
      bra   VGM_LOADER_SEARCH_UNSUPPORTED
VGM_LOADER_CHECK_ABOVE_VERSION_150
      cmpd  #$0160
      bhi   VGM_LOADER_CHECK_ABOVE_VERSION_160
      ldb   #vgm_clock_map_151_size
      bra   VGM_LOADER_SEARCH_UNSUPPORTED
VGM_LOADER_CHECK_ABOVE_VERSION_160
      cmpd  #$0161
      bhi   VGM_LOADER_CHECK_ABOVE_VERSION_161
      ldb   #vgm_clock_map_161_size
      bra   VGM_LOADER_SEARCH_UNSUPPORTED
VGM_LOADER_CHECK_ABOVE_VERSION_161
      cmpd  #$0171
      lbhi  VGM_VERSION_UNSUPPORTED
      ldb   #vgm_clock_map_171_size
VGM_LOADER_SEARCH_UNSUPPORTED
      stb   <vgmClockCounter
      leay  vgmDataBuffer,U
      leax  vgmClockMap150andBelow,PCR
VGM_LOADER_SEARCH_UNSUPPORTED_NEXT
      ldb   ,X+
      pshs  X
      bsr   CCT_VGMClock
      puls  X
      bne   VGM_UNSUPPORTED_CHIPS
      dec   <vgmClockCounter
      bne   VGM_LOADER_SEARCH_UNSUPPORTED_NEXT
VGM_LOADER_CLOCK_DONE
      ldb   #$0C
      bsr   CCT_VGMClock
      beq   VGM_LOADER_CHIP_NOT_SN76489
      lda   #'G'
      bra   VGM_ChipFound
VGM_LOADER_CHIP_NOT_SN76489
      ldd   <vgmVersion
      cmpd  #$0151
      blo   VGM_UNSUPPORTED_CHIPS
      ldb   #$74
      bsr   CCT_VGMClock
      beq   VGM_LOADER_CHIP_NOT_AY8910_VARIANT
      ; The optional type follows the four clock bytes. A missing
      ; type has the same meaning as zero (generic AY8910).
      ldd   <VGM_HeaderSize
      cmpd  #$79
      blo   VGM_GenericAY
      ldb   $78,Y
      beq   VGM_GenericAY
      cmpb  #$10              ; YM2149
      bne   VGM_UNSUPPORTED_CHIPS
      bra   VGM_PSG
VGM_GenericAY
      clrb
VGM_PSG
      lda   #'P'
      bra   VGM_ChipFound
VGM_LOADER_CHIP_NOT_AY8910_VARIANT
      ldb   #$50
      bsr   CCT_VGMClock
      beq   VGM_LOADER_CHIP_NOT_YM3812
      lda   #2
      bra   VGM_ChipFound
VGM_LOADER_CHIP_NOT_YM3812
      ldb   #$5C
      bsr   CCT_VGMClock
      beq   VGM_UNSUPPORTED_CHIPS
      lda   #1
VGM_ChipFound
      andcc #$FE
      rts
VGM_VERSION_UNSUPPORTED
      leax  strVGMinvalidVer,PCR
      clrb
      orcc  #1
      rts
VGM_UNSUPPORTED_CHIPS
      leax  strErrorVGMchips,PCR
      clrb
      orcc  #1
      rts

; B = field offset, Y = header. Z set for missing or zero clock.
; Otherwise X points at all four clock bytes. D scratch, U/Y preserved.
; At $74 we need bytes through $77. Anything past the header could
; be a command from this song or an unread byte from the previous one.
CCT_VGMClock
      clra
      leax  D,Y
      addd  #4                ; first byte past this field
      cmpd  <VGM_HeaderSize
      bhi   VGM_NoClock
      lbra  CHECK_FOR_32BIT_ZERO
VGM_NoClock
      clrb
      rts

; Test for #EXTM3U followed by CR.
; User state. X = buffer, Y = bytes actually read. Return Z on a
; match. Preserve registers, especially Y for the next format check.
CCT_IsPlaylist
      cmpy  #strPlaylistSz
      blo   PlaylistShort     ; a short read cannot match, Z is clear
      pshs  D,X,Y
      leay  strPlaylist,PCR
      ldb   #strPlaylistSz
PLAYLIST_HEADER_NEXT
      lda   ,X+
      cmpa  ,Y+
      bne   PLAYLIST_HEADER_NOT_MATCH
      decb
      bne   PLAYLIST_HEADER_NEXT
PLAYLIST_HEADER_NOT_MATCH
      puls  D,X,Y,PC
PlaylistShort
      rts

*******************************************************************************
* A CCT has no VGM signature. Check the header before selecting a chip.
* User state. A = open path, X = header, Y = bytes read. Return B =
* chip (1 OPL3, 2 OPL2, 3 PSG) on success. Carry set returns B = OS-9
* error or zero for an invalid header. Preserve X,Y,U. The caller
* owns the path. SS.Size can wait for disk, never call from IRQ.
*******************************************************************************
CCT_DataStart equ 6656
CCT_CheckHeader
      cmpy  #36               ; last required field is the clock at byte 35
      blo   CCT_BadHeader
      ldb   34,X
      beq   CCT_BadHeader
      cmpb  #3
      bhi   CCT_BadHeader
      tst   30,X              ; zero would wrap the first DEC to 255
      beq   CCT_BadHeader

      ; Todd reads exactly the declared number of blocks. A disk image
      ; can retain unused blocks after that music, so require enough
      ; payload for the count, including a partial final block.
      ; SS.Size returns X:U. Subtract header and one for the last byte.
      pshs  X,U
      ldb   #SS.Size
      os9   I$GetStt
      bcs   CCT_SizeError
      tfr   U,D
      subd  #CCT_DataStart+1
      bcc   CCT_LastBlock
      cmpx  #0
      beq   CCT_BadSize       ; no byte of music after the header
      leax  -1,X              ; borrow from the high word
CCT_LastBlock
      cmpx  #32
      bhs   CCT_EnoughBlocks  ; more than 256 blocks always cover a byte count
      ; Join the high word to the top three bits of the low word.
      ; This is (last byte >> 13), independent of a partial last block.
      pshs  A
      tfr   X,D
      lsl   ,S
      rolb
      lsl   ,S
      rolb
      lsl   ,S
      rolb
      leas  1,S
      puls  X,U
      incb                    ; last block index + 1
      beq   CCT_HeaderOK      ; 256 blocks cover any nonzero byte count
      cmpb  30,X
      blo   CCT_BadHeader     ; declared music extends beyond the file
CCT_HeaderOK
      ldb   34,X
      andcc #$FE
      rts
CCT_EnoughBlocks
      puls  X,U
      bra   CCT_HeaderOK
CCT_SizeError
      puls  X,U,PC            ; return SS.Size carry and B unchanged
CCT_BadSize
      puls  X,U
CCT_BadHeader
      clrb
      orcc  #1
      rts

; -------- CCT format file loader --------
CCT_LOADER
      lda   <songFilePath
      bsr   CCT_CheckHeader
      bcc   CCT_HeaderReady
      tstb
      lbne  READ_ERROR_EXIT
      lbra  INVALID_FILE_ERROR_EXIT
CCT_HeaderReady
      cmpb  #3
      blo   CCT_LOADER_CHECK_FOR_MMMPI
      ; if here, the number was $03 meaning its for cocopsg
      clr 	<psgClock 		; set default for 2 mhz unless we find out otherwise
      lda 	35,X 
      bne 	CCT_LOADER_SAVE_CHIPTYPE  	; clock speed for psg is correct so skip ahead 
      ; CCT is for PSG @ 1MHZ so modify the variable to set it
      lda  	#1
      sta  	<psgClock
      bra  	CCT_LOADER_SAVE_CHIPTYPE

; B still holds OPL3 (1) or OPL2 (2). Use the same detection result
; as VGM before allocating the song. No new probe or bus selection.
CCT_LOADER_CHECK_FOR_MMMPI
	lda  	<oplDetectFlag
      lbeq  VGM_OPL_NOT_PRESENT
CCT_LOADER_SAVE_CHIPTYPE
      stb   <vgmChipType
   
      ; grab total 8k block count at offset 30 bytes
      ldb   30,X
      stb   <vgmBlockCount  

      ; grab the device name from header 
      leay  strCCTdeviceName,U 
      ldb   #16         ; 16 chars in the device description
CCT_LOADER_DEVICE_NAME_NEXT_SPACE
      lda   ,X+
      lbsr  CONVERT_COCO_ASCII
      cmpa  #$20        ; remove leading space-padding
      bne   CCT_LOADER_DEVICE_NAME_STORE
      decb
      bne   CCT_LOADER_DEVICE_NAME_NEXT_SPACE
      bra   CCT_LOADER_DEVICE_NAME_EMPTY

CCT_LOADER_DEVICE_NAME_NEXT
      lda   ,X+
      lbsr  CONVERT_COCO_ASCII
CCT_LOADER_DEVICE_NAME_STORE
      sta   ,Y+
      decb 
      bne   CCT_LOADER_DEVICE_NAME_NEXT
CCT_LOADER_DEVICE_NAME_EMPTY
      clr   ,Y          ; null terminator

      ; convert title text coco ascii to normal 
      leax  vgmDataBuffer+100,U     ; 100 byte offset is song name 
      leay  strCCTtitleName,U
      ldb   #24
CCT_LOADER_TITLE_NAME_NEXT
      lda   ,X+
      lbsr   CONVERT_COCO_ASCII
      sta   ,Y+
      decb 
      bne    CCT_LOADER_TITLE_NAME_NEXT
      ; strip trailing spaces 
      ldb   #24   ; protect against an ALL-SPACE string 
CCT_LOADER_TITLE_NAME_STRIP_SPACE
      lda   ,-Y 
      cmpa  #$20
      bne   CCT_LOADER_TITLE_NAME_DONE
      decb 
      bne   CCT_LOADER_TITLE_NAME_STRIP_SPACE
CCT_LOADER_TITLE_NAME_DONE
      clr   1,Y          ; null terminator

      ; ; convert author text coco ascii to normal and remove trailing spaces  
      leay  strCCTauthorName,U
      ldb   #24
CCT_LOADER_AUTHOR_NAME_NEXT
      lda   ,X+
      lbsr  CONVERT_COCO_ASCII
      sta   ,Y+
      decb 
      bne   CCT_LOADER_AUTHOR_NAME_NEXT
      ; remove trailing spaces 
      ldb   #24
CCT_LOADER_AUTHOR_NAME_STRIP_SPACE
      lda   ,-Y 
      cmpa  #$20
      bne   CCT_LOADER_AUTHOR_NAME_DONE
      decb              ; protect against an ALL-SPACES string 
      bne   CCT_LOADER_AUTHOR_NAME_STRIP_SPACE
CCT_LOADER_AUTHOR_NAME_DONE
      clr   1,Y          ; null terminator

      ; seek file pointer to start of VGM data inside CCT file 
      lda   <songFilePath
      ldx   #0
      ldu   #CCT_DataStart
      os9   I$Seek 
      lbcs  READ_ERROR_EXIT
      ldu   <uRegImage              ; restore original value 

      ; initialize pointers and counters for read loop 
      ldb   <vgmBlockCount
      stb   <blockCounter
      leax  vgmBlockMap,U
      stx   <vgmBlockMapPtr

CCT_LOADER_REQUEST_NEXT_BLOCK
      ldy   #$2000            ; read 8k
      lbsr  CCT_READ_BLOCK
      cmpy  #$2000            ; a CCT file can end in a partial block
      bne   CCT_LOADER_READ_FILE_EOF
      ; decrement block counter and loop back if there are more to do
      dec   <blockCounter
      bne   CCT_LOADER_REQUEST_NEXT_BLOCK
CCT_LOADER_READ_FILE_EOF
      ; close the song file path since we are done with it now
      lda  	<songFilePath
      os9  	I$Close 
      lda   #$FF
      sta   <songFilePath

      lbsr  PRINT_NEWLINE_OS9

      ; display title/author info 
      leax  strCCTdeviceMsg,PCR
      lbsr  PRINT_STR_OS9
      leax  strCCTdeviceName,U
      lbsr  PRINT_STR_OS9
      leax  strCCTauthorMsg,PCR
      lbsr  PRINT_STR_OS9
      leax  strCCTauthorName,U
      lbsr  PRINT_STR_OS9
      leax  strCCTtitleMsg,PCR
      lbsr  PRINT_STR_OS9
      leax  strCCTtitleName,U
      lbsr  PRINT_STR_OS9
      lbsr  PRINT_NEWLINE_OS9
      lbra  PLAY_VGM_DATA

; -------- END CCT format file loader --------

*******************************************************************************
* Three file decoders, one clock
*
* A command can cross an 8 KiB boundary. Read the entire command before
* sending it. No hardware slot is held here, even if mapping takes time.
* Each chip has its own command bytes but shares waits, loops and stop.
*******************************************************************************
PLAY_VGM_DATA
      ldu   <uRegImage

      tst   <abortFlag
      lbne  EXIT_DEALLOCATE_RAM
      leax  strPlayingFrozen,PCR
      lbsr  PRINT_STR_OS9

      ; what type of chip are we playing to?
      lda  	<vgmChipType
      cmpa  #3
      blo  	PLAY_CHIP_OPL
      lbeq  PLAY_CHIP_YM2149_CCT
      cmpa  #'G'        ; CoCo GMC
      lbeq  PLAY_CHIP_SN76489
      cmpa  #'P' 		; CoCoPSG 
      lbeq  PLAY_CHIP_YM2149
      ;cmpa  #'S'        ; Speech/Sound Cart 
      ;lbeq  PLAY_CHIP_AY8910
      ; catch any weird unexpected value here and throw error 
      lbra  UNKNOWN_ERROR_EXIT

PLAY_CHIP_OPL
      lda   <mpiOPL
      ldb   #CCT_OPL0
      lbsr  CCT_START_CHIP
      lbsr  OPL_RESET

      ; swap in the first block of the song data 
      leax  vgmBlockMap,U 
      ldy   #0                ; byte offset in the first block
VGM_CMD_START_DATA_LOOP
      lbsr  CCT_MAP_SONG
      lbcs  UNEXPECTED_END_ERROR_EXIT
VGM_NEXT_COMMAND
      tst   <abortFlag
      lbne  VGM_WAIT_ABORTED
      cmpy  <vgmBufferEndPtr
      blo   VGM_NEXT_COMMAND_SKIP
      lbsr  VGM_GET_RAM_BLOCK
      lbcs  UNEXPECTED_END_ERROR_EXIT
VGM_NEXT_COMMAND_SKIP
      lda   ,Y+                     ; 6/5 cycles 
      cmpa  #$5A                    ; 2 cycles
      beq   VGM_CMD_CHIP_1    ; 3 cycles 
      cmpa  #$5E                    ; 2 cycles
      beq   VGM_CMD_CHIP_1          ; 3 cycles 
      cmpa  #$AA                    ; 2 cycles
      beq   VGM_CMD_CHIP_2  ; 3 cycles 
      cmpa  #$5F                    ; 2 cycles
      beq   VGM_CMD_CHIP_2  ; 3 cycles 
      cmpa  #$61                    ; 2 cycles
      lbeq  VGM_CMD_WAIT_MANUAL
      cmpa  #$62                    ; 2 cycles
      lbeq  VGM_CMD_WAIT_735       
      cmpa  #$63                    ; 2 cycles
      lbeq  VGM_CMD_WAIT_882       
      cmpa  #$80                    ; 2 cycles
      bhs   VGM_NEXT_COMMAND        ; 3 cycles 
      cmpa  #$70                    ; 2 cycles
      lbhs  VGM_CMD_WAIT_4_BIT     
      cmpa  #$66                    ; 2 cycles
      lbeq  VGM_CHECK_FOR_LOOP                 
      bra   VGM_NEXT_COMMAND        ; 3 cycles 

VGM_CMD_CHIP_1
      sta   <oplCommand
      cmpy  <vgmBufferEndPtr
      blo   VGM_CMD_CHIP_1_SKIP           ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK             ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT     ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_CMD_CHIP_1_SKIP
      lda   ,Y+                           ; 6/5 cycles 
      cmpy  <vgmBufferEndPtr
      blo   VGM_CMD_CHIP_1_SKIP_AGAIN     ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK             ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT     ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_CMD_CHIP_1_SKIP_AGAIN
      ldb   ,Y+                           ; 6/5 cycles 
      lbsr  CCT_WRITE_OPL0
      lbcs  VGM_WAIT_ABORTED
      lbra  VGM_NEXT_COMMAND              ; 5/4 cycles 

VGM_CMD_CHIP_2
      sta   <oplCommand
      cmpy  <vgmBufferEndPtr
      blo   VGM_CMD_CHIP_2_SKIP           ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK             ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT     ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_CMD_CHIP_2_SKIP
      lda   ,Y+                           ; 6/5 cycles 
      cmpy  <vgmBufferEndPtr
      blo   VGM_CMD_CHIP_2_SKIP_AGAIN     ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK             ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT     ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_CMD_CHIP_2_SKIP_AGAIN
      ldb   ,Y+                           ; 6/5 cycles 
      lbsr  CCT_WRITE_OPL1
      lbcs  VGM_WAIT_ABORTED
      lbra  VGM_NEXT_COMMAND              ; 5/4 cycles 

VGM_CMD_WAIT_MANUAL
      cmpy  <vgmBufferEndPtr
      blo   VGM_CMD_WAIT_MANUAL_SKIP_1          ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK                   ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT           ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_CMD_WAIT_MANUAL_SKIP_1
      ldb   ,Y+                                 ; 6/5 cycles 
      cmpy  <vgmBufferEndPtr
      blo   VGM_CMD_WAIT_MANUAL_SKIP_2          ; 3 cycles
      lbsr  VGM_GET_RAM_BLOCK                   ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT           ; 5 cycles (if 6809, add 1 extra cycle if branch is taken) 
VGM_CMD_WAIT_MANUAL_SKIP_2
      lda   ,Y+                                 ; 6/5 cycles

VGM_WAIT_SAMPLES
      lbsr  CCT_WAIT_SAMPLES
      bcs   VGM_WAIT_ABORTED
      lbra  VGM_NEXT_COMMAND

; Adjacent NTSC waits have no chip writes between them. Add up
; to sixteen while Y stays in this song block. Never read the
; following block here. Todd's main loop handles that boundary.
; User state, A = $62, Y = next command. Preserve X and U.
; Return total samples in D to the same fractional clock. At most
; 11,760 samples add at most 16 ticks to a gap below 4096 ticks.
; Group waits to reduce refill time.
; IRQ timing and the 24-block reserve stay unchanged.
VGM_CMD_WAIT_735
      pshs  X
      ldx   #735
CCT_NextFrame
      cmpy  <vgmBufferEndPtr
      bhs   CCT_FramesReady
      cmpa  ,Y
      bne   CCT_FramesReady
      leay  1,Y
      leax  735,X
      cmpx  #16*735
      blo   CCT_NextFrame
CCT_FramesReady
      tfr   X,D
      puls  X
      bra   VGM_WAIT_SAMPLES
VGM_CMD_WAIT_882
      ldd   #882
      bra  VGM_WAIT_SAMPLES
VGM_CMD_WAIT_4_BIT
      clra                          ; 2/1 cycles 
      ldb   -1,Y                    ; 5 cycles 
      subb  #$70                    ; 2 cycles 
      incb                          ; 2/1 cycles 
      bra   VGM_WAIT_SAMPLES        ; 3 cycles 

VGM_WAIT_ABORTED
VGM_WAIT_ABORTED_END
      lbra  VGM_OPL_END

VGM_CHECK_FOR_LOOP
      lbsr  CCT_Repeat
      lbcs  CCT_BadRepeat
      beq   VGM_WAIT_ABORTED_END
      lbra  VGM_CMD_START_DATA_LOOP

********************************************
* GMC uses one data byte. The same queue holds the byte and its time.
PLAY_CHIP_SN76489
      lda   <mpiGMC
      ldb   #CCT_GMC
      lbsr  CCT_START_CHIP

      ; swap in the first block of the song data 
      leax  vgmBlockMap,U 
      ldy   #0                ; byte offset in the first block
VGM_SN76489_CMD_START_DATA_LOOP
      lbsr  CCT_MAP_SONG
      lbcs  UNEXPECTED_END_ERROR_EXIT
VGM_SN76489_NEXT_COMMAND
      tst   <abortFlag
      lbne  VGM_SN76489_WAIT_ABORTED
      cmpy  <vgmBufferEndPtr
      blo   VGM_SN76489_NEXT_COMMAND_SKIP
      lbsr  VGM_GET_RAM_BLOCK
      lbcs  UNEXPECTED_END_ERROR_EXIT
VGM_SN76489_NEXT_COMMAND_SKIP
      lda   ,Y+                     	; 6/5 cycles 
      cmpa  #$50   				; 2 cycles
      beq   VGM_SN76489_CMD_CHIP 		; 3 cycles
      cmpa  #$61                    	; 2 cycles
      beq  	VGM_SN76489_CMD_WAIT_MANUAL    ; 3 cycles 
      cmpa  #$62                    	; 2 cycles
      lbeq  VGM_SN76489_CMD_WAIT_735       
      cmpa  #$63                    ; 2 cycles
      lbeq  VGM_SN76489_CMD_WAIT_882       
      cmpa  #$80                    ; 2 cycles
      bhs   VGM_SN76489_NEXT_COMMAND        ; 3 cycles 
      cmpa  #$70                    ; 2 cycles
      lbhs  VGM_SN76489_CMD_WAIT_4_BIT     
      cmpa  #$66                    ; 2 cycles
      lbeq  VGM_SN76489_CHECK_FOR_LOOP                 
      bra   VGM_SN76489_NEXT_COMMAND        ; 3 cycles 

VGM_SN76489_CMD_CHIP
      cmpy  <vgmBufferEndPtr
      blo   VGM_SN76489_CMD_CHIP_SKIP      ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK             ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT     ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_SN76489_CMD_CHIP_SKIP
      lda   ,Y+                           ; 6/5 cycles 
      lbsr  CCT_WRITE_GMC
      lbcs  VGM_SN76489_WAIT_ABORTED
      lbra  VGM_SN76489_NEXT_COMMAND       ; 5/4 cycles 
VGM_SN76489_CMD_WAIT_MANUAL
      cmpy  <vgmBufferEndPtr
      blo   VGM_SN76489_CMD_WAIT_MANUAL_SKIP_1          ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK                   ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT           ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_SN76489_CMD_WAIT_MANUAL_SKIP_1
      ldb   ,Y+                                 ; 6/5 cycles 
      cmpy  <vgmBufferEndPtr
      blo   VGM_SN76489_CMD_WAIT_MANUAL_SKIP_2          ; 3 cycles
      lbsr  VGM_GET_RAM_BLOCK                   ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT           ; 5 cycles (if 6809, add 1 extra cycle if branch is taken) 
VGM_SN76489_CMD_WAIT_MANUAL_SKIP_2
      lda   ,Y+                                 ; 6/5 cycles

VGM_SN76489_WAIT_SAMPLES
      lbsr  CCT_WAIT_SAMPLES
      bcs   VGM_SN76489_WAIT_ABORTED
      lbra  VGM_SN76489_NEXT_COMMAND

VGM_SN76489_CMD_WAIT_735
      ldd   #735
      bra  VGM_SN76489_WAIT_SAMPLES
VGM_SN76489_CMD_WAIT_882
      ldd   #882
      bra  VGM_SN76489_WAIT_SAMPLES
VGM_SN76489_CMD_WAIT_4_BIT
      clra                          ; 2/1 cycles 
      ldb   -1,Y                    ; 5 cycles 
      subb  #$70                    ; 2 cycles 
      incb                          ; 2/1 cycles 
      bra   VGM_SN76489_WAIT_SAMPLES        ; 3 cycles 

VGM_SN76489_WAIT_ABORTED
VGM_SN76489_WAIT_ABORTED_END
      lbra  VGM_SN76489_END

VGM_SN76489_CHECK_FOR_LOOP
      lbsr  CCT_Repeat
      lbcs  CCT_BadRepeat
      beq   VGM_SN76489_WAIT_ABORTED_END
      lbra  VGM_SN76489_CMD_START_DATA_LOOP

***********************************
* CoCoPSG uses a register and value. Keep its clock setting with the
* track so the driver can restore the original setting on every exit.
PLAY_CHIP_YM2149   
PLAY_CHIP_YM2149_CCT
      lda   <mpiPSG
      ldb   #CCT_PSG
      lbsr  CCT_START_CHIP
      ; swap in the first block of the song data 
      leax  vgmBlockMap,U 
      ldy   #0                ; byte offset in the first block
VGM_YM2149_CMD_START_DATA_LOOP
      lbsr  CCT_MAP_SONG
      lbcs  UNEXPECTED_END_ERROR_EXIT
VGM_YM2149_NEXT_COMMAND
      tst   <abortFlag
      lbne  VGM_YM2149_WAIT_ABORTED
      cmpy  <vgmBufferEndPtr
      blo   VGM_YM2149_NEXT_COMMAND_SKIP
      lbsr  VGM_GET_RAM_BLOCK
      lbcs  UNEXPECTED_END_ERROR_EXIT
VGM_YM2149_NEXT_COMMAND_SKIP
      lda   ,Y+                     	; 6/5 cycles 
      cmpa  #$A0   				; 2 cycles
      beq   VGM_YM2149_CMD_CHIP 		; 3 cycles
      cmpa  #$61                    	; 2 cycles
      beq  	VGM_YM2149_CMD_WAIT_MANUAL    ; 3 cycles 
      cmpa  #$62                    	; 2 cycles
      lbeq  VGM_YM2149_CMD_WAIT_735       
      cmpa  #$63                    ; 2 cycles
      lbeq  VGM_YM2149_CMD_WAIT_882       
      cmpa  #$80                    ; 2 cycles
      bhs   VGM_YM2149_NEXT_COMMAND        ; 3 cycles 
      cmpa  #$70                    ; 2 cycles
      lbhs  VGM_YM2149_CMD_WAIT_4_BIT     
      cmpa  #$66                    ; 2 cycles
      lbeq  VGM_YM2149_CHECK_FOR_LOOP                 
      bra   VGM_YM2149_NEXT_COMMAND        ; 3 cycles 

; Example: $A0 $07 | $3E with the bar at an 8 KiB boundary.
; VGM_GET_RAM_BLOCK preserves A = $07 across the remap. Read $3E
; into B from the new block. CCT_WRITE_PSG queues both bytes together.
VGM_YM2149_CMD_CHIP
      cmpy  <vgmBufferEndPtr
      blo   VGM_YM2149_CMD_CHIP_SKIP      ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK             ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT     ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_YM2149_CMD_CHIP_SKIP
      lda   ,Y+                           ; 6/5 cycles 
      cmpy  <vgmBufferEndPtr
      blo   VGM_YM2149_CMD_CHIP_SKIP_AGAIN ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK             ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT     ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_YM2149_CMD_CHIP_SKIP_AGAIN
      ldb   ,Y+                           ; 6/5 cycles 
      lbsr  CCT_WRITE_PSG
      lbcs  VGM_YM2149_WAIT_ABORTED
      lbra  VGM_YM2149_NEXT_COMMAND       ; 5/4 cycles 
VGM_YM2149_CMD_WAIT_MANUAL
      cmpy  <vgmBufferEndPtr
      blo   VGM_YM2149_CMD_WAIT_MANUAL_SKIP_1          ; 3 cycles 
      lbsr  VGM_GET_RAM_BLOCK                   ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT           ; 5 cycles (if 6809, add 1 extra cycle if branch is taken)
VGM_YM2149_CMD_WAIT_MANUAL_SKIP_1
      ldb   ,Y+                                 ; 6/5 cycles 
      cmpy  <vgmBufferEndPtr
      blo   VGM_YM2149_CMD_WAIT_MANUAL_SKIP_2          ; 3 cycles
      lbsr  VGM_GET_RAM_BLOCK                   ; 9/7 cycles 
      lbcs  UNEXPECTED_END_ERROR_EXIT           ; 5 cycles (if 6809, add 1 extra cycle if branch is taken) 
VGM_YM2149_CMD_WAIT_MANUAL_SKIP_2
      lda   ,Y+                                 ; 6/5 cycles

; D counts samples, not CPU cycles. Carry returns a stop or queue
; failure to this chip's normal exit. X and Y still locate the file.
VGM_YM2149_WAIT_SAMPLES
      lbsr  CCT_WAIT_SAMPLES
      bcs   VGM_YM2149_WAIT_ABORTED
      lbra  VGM_YM2149_NEXT_COMMAND

VGM_YM2149_CMD_WAIT_735
      ldd   #735
      bra  VGM_YM2149_WAIT_SAMPLES
VGM_YM2149_CMD_WAIT_882
      ldd   #882
      bra  VGM_YM2149_WAIT_SAMPLES
VGM_YM2149_CMD_WAIT_4_BIT
      clra                          ; 2/1 cycles 
      ldb   -1,Y                    ; 5 cycles 
      subb  #$70                    ; 2 cycles 
      incb                          ; 2/1 cycles 
      bra   VGM_YM2149_WAIT_SAMPLES        ; 3 cycles 

VGM_YM2149_WAIT_ABORTED
VGM_YM2149_WAIT_ABORTED_END
      lbra  VGM_YM2149_END

VGM_YM2149_CHECK_FOR_LOOP
      lbsr  CCT_Repeat
      lbcs  CCT_BadRepeat
      beq   VGM_YM2149_WAIT_ABORTED_END
      lbra  VGM_YM2149_CMD_START_DATA_LOOP

; All three decoders arrive here at $66. User state, U preserved.
; C set rejects an endless pass without a positive wait. Otherwise
; Z set ends the song, Z clear returns X,Y ready for CCT_MAP_SONG.
; D scratch. Finite repeats always have a bound, even with no waits.
; An endless marker can wait for room just like a chip write. Return
; through the normal end path on cancellation or a queue error.
CCT_Repeat
      lda   vgmLoopCount,U
      beq   CCT_NoRepeat
      bmi   CCT_Endless
      dec   vgmLoopCount,U
      bra   CCT_LoopPosition
CCT_Endless
      ; A loop back to $66 can spin forever before the queue fills.
      ; A real wait, even one sample, clears this flag on each pass.
      tst   loopNeedsWait,U
      bne   CCT_NoProgress
      inc   loopNeedsWait,U
      tst   quietLoop,U
      beq   CCT_MarkLoop
      lbsr  CCT_GroupRest
      bcs   CCT_NoRepeat
CCT_MarkLoop
      ldb   #CCT_Loop
      lbsr  CCT_QUEUE
      bcs   CCT_NoRepeat      ; queue failure already recorded in playError
      ldd   <songTick
      std   loopTick,U
      ldd   <samplesLeft
      std   loopFraction,U
      lda   #1
      sta   quietLoop,U
CCT_LoopPosition
      ldx   vgmLoopBlockPtr,U
      ldy   vgmLoopStart,U
      andcc #$FA              ; clear C and Z even for offset zero
      rts
CCT_NoRepeat
      clra                    ; C clear, Z set
      rts
CCT_NoProgress
      orcc  #1
      rts

; User state. A whole repeat without writes holds the same sound.
; For sub-tick loops, queue one boundary per group of complete passes.
; A one-sample loop would otherwise require 44,100 remaps per second.
; Preserve X,Y,U. D scratch. Carry set on cancellation or queue error.
CCT_GroupRest
      ldd   <songTick
      subd  loopTick,U
      ; Convert whole ticks back to samples, then subtract the
      ; starting fraction. Leave room for the final fraction too.
      ; Longer rests use the ordinary decoder. At 736 samples/tick
      ; this loop adds at most 88 times, once per measured repeat.
      cmpd  #($FFFF/SamplesPerTick)-1
      bhi   CCT_RestDone
      pshs  X
      tfr   D,X
      ldd   <samplesLeft
      cmpx  #0
      beq   CCT_RestLength
CCT_RestTicks
      addd  #SamplesPerTick
      leax  -1,X
      bne   CCT_RestTicks
CCT_RestLength
      subd  loopFraction,U
      puls  X
      bls   CCT_RestDone      ; need a positive, complete pass
      ; Once a whole repeat contains only waits, rereading it
      ; cannot change a register. A split $61 would otherwise map
      ; two blocks per group during a silent repeat.
      ; Keep the duration in X across the ordinary wait and queue
      ; calls. Each group still has a deadline for the clock.
      bsr   CCT_RestSpan
      pshs  X
      tfr   D,X
CCT_PlayRest
      tst   <abortFlag
      bne   CCT_RestCancel
      tfr   X,D
      lbsr  CCT_WAIT_SAMPLES
      bcs   CCT_RestCancel
      ldb   #CCT_Loop
      lbsr  CCT_QUEUE
      bcs   CCT_RestCancel
      bra   CCT_PlayRest
CCT_RestCancel
      orcc  #1
      puls  X,PC

; User state. D = samples in one verified repeat. Preserve X,Y,U.
; Double only short passes, at most ten times. 735 becomes 1,470.
; At 736 or above keep one pass and its own deadline. The clock
; still receives a loop marker even when the repeat has no writes.
CCT_RestSpan
      cmpd  #SamplesPerTick
      bhs   CCT_SpanReady
      lslb
      rola
      bra   CCT_RestSpan
CCT_SpanReady
      rts
CCT_RestDone
      clrb
      rts

*******************************************************************************
* Following the song across blocks and loops
*
* The old reader selected the next 8 KiB by writing $FFA9. OS-9 may
* restore a different mapping on a task switch. Let F$MapBlk choose
* the address and add the loop offset to that address on every repeat.
*******************************************************************************
; User state, interrupts enabled. At a boundary use offset zero. On entry
; or a loop, CCT_MAP_SONG takes the byte offset in Y. X points to the
; next block number. Return X advanced, Y at the next byte, U unchanged.
; Preserve D across a split command (A may hold a register, B a wait byte).
; Carry set means missing data or a map error. The caller stops the chip.
; ------------------------------------------------------------------------
VGM_GET_RAM_BLOCK
      ldy   #0
CCT_MAP_SONG
      pshs  D
      cmpx  <vgmBlockMapPtr
      bhs   CCT_MAP_ERROR
      ; A short repeat often starts in the block we just finished.
      ; Keep its OS-9 mapping. Clearing and remapping the same
      ; block on every pass can hold up the next queue handoff.
      lda   <mappedBlock
      beq   CCT_MAP_NEXT
      cmpa  ,X
      beq   CCT_SameBlock
      lbsr  CCT_UNMAP_BLOCK
CCT_MAP_NEXT
      clra
      ldb   ,X
      pshs  X
      tfr   D,X
      lbsr  CCT_MAP_BLOCK
      puls  X
      bcs   CCT_MAP_OS_ERROR

CCT_SameBlock
      leax  1,X
      ; The limit is one byte past the last valid byte. A loop
      ; offset is relative to this block, independent of the mapped address.
      ldd   #$2000
      cmpx  <vgmBlockMapPtr
      blo   CCT_MAP_LIMIT
      ldd   <lastBlockSize
CCT_MAP_LIMIT
      addd  <mappedBase
      std   <vgmBufferEndPtr
      ldd   <mappedBase
      leay  D,Y
      cmpy  <vgmBufferEndPtr
      bhs   CCT_MAP_ERROR
      andcc #$FE
      puls  D,PC
CCT_MAP_OS_ERROR
      stb   <mapError         ; save the map error until the clock has stopped
CCT_MAP_ERROR
      orcc  #1
      puls  D,PC

*******************************************************************************
* From sample waits to clock deadlines
*
* The original loop counted CPU cycles. A disk read could take the CPU
* away for half a second, then the player still owed the whole wait.
* Now the decoder runs ahead. Only the driver waits for a deadline.
*
* Follow VGM_YM2149_WAIT_SAMPLES here. 735 samples = 1 nominal 60 Hz tick.
* Wait 400 and the next write is due at tick 1. Keep those 400 samples.
* Another 335 gives 735. Both writes belong to the first tick
* in file order. NTSC actually takes about 736 samples per tick.
* One more sample completes that tick. Rounding each wait would take two.
* CCT_PUT rounds a copy. IRQ may leave a late write for its next pass
* when Budget runs out. That never changes the decoder's samplesLeft.
*******************************************************************************
; User state, D = unsigned wait. Preserve X,Y,U. Return carry on stop or
; error. Divide before adding the fraction so even $FFFF cannot overflow.
; The 735 and 882 commands still express samples, independent of our clock.
CCT_WAIT_SAMPLES
      ; The header sample count is optional. Trust the decoded wait.
      cmpd  #0
      beq   CCT_CountWait
      clr   loopNeedsWait,U
CCT_CountWait
      pshs  X
      ldx   <songTick
CCT_WHOLE_TICKS
      cmpd  #SamplesPerTick
      blo   CCT_ADD_FRACTION
      subd  #SamplesPerTick
      leax  1,X
      bra   CCT_WHOLE_TICKS
CCT_ADD_FRACTION
      addd  <samplesLeft
      cmpd  #SamplesPerTick
      blo   CCT_KEEP_FRACTION
      subd  #SamplesPerTick
      leax  1,X
CCT_KEEP_FRACTION
      std   <samplesLeft
      stx   <songTick
      tfr   X,D
      puls  X
      ; Endless playback has no final block to start the clock.
      ; After three seconds of score, hand off even a few writes.
      ; A dense stream can still fill all 24 blocks as before.
      tst   vgmLoopCount,U
      bpl   CCT_TestGap
      subd  blockTick,U
      cmpd  #CCT_LeadTicks
      blo   CCT_WAIT_DONE
      ldb   #CCT_Slice
      lbra  CCT_QUEUE
CCT_TestGap
      subd  <lastEvent
      bmi   CCT_WAIT_DONE         ; last write rounded up one tick
      cmpd  #CCT_MaxGap
      bhs   CCT_LONG_REST
CCT_WAIT_DONE
      clrb
      rts
CCT_LONG_REST
      ; Even a silent loop must let the driver advance across tick wrap.
      ldb   #CCT_Gap
      bra   CCT_QUEUE

*******************************************************************************
* Send the music ahead of the reader
*
* Keep two OS-9 mappings separate. X and Y follow the original song.
* queueNext points into a second block for decoded writes. Unmap it
* before publishing it. Only then can the clock see those records.
* This gives the music time to play even during repeated disk reads.
*
* Repeated OPL writes at one deadline
*
* A whole instrument setup can use the same opcode without a wait.
* Queue its first write normally. While the opcode matches, reuse the
* bank and deadline. Leave split commands and the last record of a
* queue block to the normal reader. It already knows how to remap
* the song and hand a full block to the clock.
*
* Why take this shortcut? A disk task can leave us just a few short
* turns on the CPU. On an emulated HD6309, filling another 23 blocks
* of 61-write groups before playback took 2.33 s instead of 4.92 s.
* No extra queue space or time in the interrupt handler is needed.
*******************************************************************************
; User state. D = register:value. The reader saved the opcode before
; fetching either byte, since they can straddle two mappings. X and U
; survive. Y advances past complete commands only. D scratch. Propagate
; carry from CCT_QUEUE. During a run, leave a signal for VGM_NEXT_COMMAND.
; The clock cannot see this block until CCT_PUBLISH. Interrupts stay on.
CCT_WRITE_OPL0
      std   <eventValue
      ldb   #CCT_OPL0
      bra   CCT_OPL_FIRST
CCT_WRITE_OPL1
      std   <eventValue
      ldb   #CCT_OPL1
CCT_OPL_FIRST
      bsr   CCT_QUEUE
      bcs   CCT_OPL_RETURN
      pshs  X
      ldx   <queueNext
      bne   CCT_CopyRun
      bra   CCT_OPL_DONE
CCT_CopyRun
      stb   <oplBank          ; CCT_QUEUE restores the operation in B
      ldd   <vgmBufferEndPtr
      subd  #2                ; need opcode, register and value together
      std   <oplLimit
CCT_OPL_MORE
      cmpy  <oplLimit
      bhs   CCT_OPL_DONE
      cmpx  <queueLast
      bhs   CCT_OPL_DONE
      tst   <abortFlag
      bne   CCT_OPL_DONE
      lda   ,Y
      cmpa  <oplCommand
      bne   CCT_OPL_DONE      ; leave waits and bank changes for Todd's loop
      ldd   <lastEvent
      std   ,X++
      lda   <oplBank
      sta   ,X+
      leay  1,Y
      ldd   ,Y++
      std   ,X++
      bra   CCT_OPL_MORE
CCT_OPL_DONE
      stx   <queueNext
      clrb
      puls  X
CCT_OPL_RETURN
      rts

; GMC supplies one byte in A. PSG supplies register:value in D.
CCT_WRITE_GMC
      sta   <eventValue+1
      ldb   #CCT_GMC
      bra   CCT_QUEUE
CCT_WRITE_PSG
      std   <eventValue
      ldb   #CCT_PSG

; User state, B = operation. Preserve B, the file cursor X,Y and U.
; Carry set on cancellation or failure. Round once at the write, leaving
; the fraction in samplesLeft for the next wait.
CCT_QUEUE
      pshs  B,X,Y
      ldx   <queueNext
      bne   CCT_PUT
CCT_BORROW
      tst   <abortFlag
      lbne  CCT_QUEUE_CANCEL
      ldb   #CCT_Borrow
      lda   <soundPath
      os9   I$GetStt
      bcc   CCT_MAP_QUEUE
      cmpb  #E$DevBsy          ; all blocks still belong to the clock
      lbne  CCT_QUEUE_ERROR
      lbsr  CCT_PAUSE
      lbcs  CCT_QUEUE_ERROR
      bra   CCT_BORROW
CCT_MAP_QUEUE
      lbsr  CCT_MapLower
      tfr   U,X
      ldu   <uRegImage
      lbcs  CCT_QUEUE_ERROR
      stx   <queueBase
      leay  CCT_Bytes-CCT_Record,X  ; CCT_PUT writes the final record
      sty   <queueLast
CCT_PUT
      ldd   <songTick
      ldy   <samplesLeft
      beq   CCT_ON_TICK
      addd  #1
CCT_ON_TICK
      std   <lastEvent
      std   ,X++
      lda   ,S
      sta   ,X+
      ldd   <eventValue
      std   ,X++
      stx   <queueNext
      lda   ,S
      cmpa  #CCT_End
      beq   CCT_PUBLISH
      ; A timed slice also ends measurement. Even a rest spanning
      ; a 16-bit clock wrap must never look like a sub-tick loop.
      clr   quietLoop,U       ; CCT_Repeat starts a fresh measurement
      cmpa  #CCT_Slice
      beq   CCT_PUBLISH
      tfr   X,D
      subd  <queueBase
      cmpd  #CCT_Bytes
      bhs   CCT_PUBLISH
      bra   CCT_ACCEPTED
CCT_PUBLISH
      ldd   <songTick
      std   blockTick,U
      lbsr  CCT_CLEAR_QUEUE
      ldx   #0
      lda   ,S
      cmpa  #CCT_End
      beq   CCT_StartQueue
      cmpa  #CCT_Slice
      bne   CCT_HAND_OFF
CCT_StartQueue
      leax  1,X
CCT_HAND_OFF
      ldb   #CCT_Publish
      lda   <soundPath
      os9   I$SetStt
      lbcs  CCT_QUEUE_ERROR
CCT_ACCEPTED
      clrb
      puls  B,X,Y,PC
CCT_QUEUE_ERROR
      lbsr  CCT_SOUND_ERROR
CCT_QUEUE_CANCEL
      orcc  #1
      puls  B,X,Y,PC

; Release our view, leaving the physical block with the driver.
; User state. Preserve X,Y,U. D and flags scratch. A failed clear
; exits through CCT_UnmapFailed before any publication or reuse.
CCT_CLEAR_QUEUE
      ldu   <queueBase
      lbsr  CCT_ClearBlock
      ldu   <uRegImage
      clra
      clrb
      std   <queueNext
      rts

; User state. Preserve the pending deadline in X. F$Sleep can
; return early on a signal. If cancellation is already recorded,
; return carry clear so the caller reaches its abortFlag check.
; Otherwise carry/B describe a failed sleep.
CCT_PAUSE
      pshs  X
      ldx   #2
      os9   F$Sleep
      bcc   CCT_PAUSED
      tst   <abortFlag
      beq   CCT_PAUSED
      clrb
CCT_PAUSED
      puls  X,PC

*******************************************************************************
* Waiting for the last note
*
* Decoding can finish seconds before the listener hears the last note.
* Give the end marker its own time, including any final rest. Wait for
* the driver to mute before starting another track. BREAK skips the wait.
*******************************************************************************
; User state. D,X,Y scratch. U preserved. Check playError for decode
; errors and abortFlag for a stop request before queuing the final record.
CCT_FINISH
      ldx   <playError
      bne   CCT_CANCEL
      tst   <abortFlag
      bne   CCT_CANCEL
      ldb   #CCT_End
      lbsr  CCT_QUEUE
      bcs   CCT_CANCEL
CCT_DRAIN
      tst   <abortFlag
      bne   CCT_CANCEL
      ldb   #CCT_Status
      lda   <soundPath
      os9   I$GetStt
      bcs   CCT_DRAIN_ERROR
      tfr   X,D                ; ignore display reserve in A
      cmpb  #CCT_Done
      bne   CCT_StillPlaying
      bra   CCT_CANCEL
CCT_StillPlaying
      cmpb  #CCT_Running
      bne   CCT_UNDERRUN
      lbsr  CCT_PAUSE
      bcc   CCT_DRAIN
CCT_DRAIN_ERROR
      bsr   CCT_SOUND_ERROR
CCT_CANCEL
      ldx   <queueNext
      beq   CCT_STOP_CLOCK
      bsr   CCT_CLEAR_QUEUE
CCT_STOP_CLOCK
      ldx   #0
      ldb   #CCT_Stop
      lda   <soundPath
      os9   I$SetStt
      bcs   CCT_SOUND_ERROR
      rts
CCT_UNDERRUN
      ldb   #E$NotRdy
      bra   CCT_DRAIN_ERROR

; User state. B = OS-9 error from a sound or mapping request, or
; a failed sleep without cancellation. Keep the first error and
; any earlier decoder message. playError selects final cleanup;
; abortFlag (and the foreground signal latch) remain independent.
; X/flags scratch. Return carry set; no playback resumes on failure.
CCT_SOUND_ERROR
      tst   <soundError
      bne   CCT_SoundReason
      stb   <soundError
CCT_SoundReason
      ldx   <playError
      bne   CCT_SOUND_FAILED
      leax  strSoundError,PCR
      stx   <playError
CCT_SOUND_FAILED
      orcc  #1
      rts

*******************************************************************************
* Open one OS-9 path before the decoder can touch the chip
*
* F$Fork makes the loader's primary module hold the group. Even
* S$Kill releases that link. Once I$Open succeeds, IOMan holds the
* driver itself. A fatal exit now goes through the same final Close
* as a normal exit, including the gap before the first song.
*******************************************************************************
; User state, X = filename, U = player data. Preserve both. Return
; the open result in carry/B. D/Y scratch. F$Fork may read the disk.
CCT_OPEN_SOUND
      pshs  X
      ldx   #3                ; give Shell time to enter F$Wait
      os9   F$Sleep
      bcs   OpenReturn
      lbsr  CCT_LoadSound
      bcs   OpenReturn
      bsr   CCT_OpenPath
      pshs  CC,B              ; report open status even if the loader died
      lbsr  CCT_CollectLoader
      puls  CC,B
OpenReturn
      puls  X,PC

; User state, U preserved, D/X/Y scratch. Carry/B report open errors.
CCT_OpenPath
      ; A busy disk reader can hold a system page briefly. After
      ; IOMan unwinds a failed open, yield before retrying only 207.
      lda   #16
      pshs  A
RetryOpen
      leax  soundDevice,PCR
      lda   #UPDAT.
      os9   I$Open
      bcc   PathReady
      cmpb  #E$MemFul
      bne   OpenError
      dec   ,S
      beq   OpenError
      ldx   #1
      os9   F$Sleep
      bcs   OpenError
      ; A signal stops retries. Keep it in abortFlag for cleanup.
      ; Report the original open error to Shell.
      tst   <abortFlag
      beq   RetryOpen
      ldb   #E$MemFul
OpenError
      orcc  #1
      bra   OpenDone
PathReady
      sta   <soundPath
      clrb
OpenDone
      leas  1,S
      rts

; User state, A = slot and B = chip. Restart time for a new track,
; never at a loop point. D,X,Y scratch. Failure goes to load cleanup.
CCT_START_CHIP
      clr   quietLoop,U
      clr   loopNeedsWait,U   ; a new song starts a fresh pass
      sta   <playSlot
      tfr   D,X
      lda   <oplDetectFlag
      ldb   <psgClock
      tfr   D,Y
      ldb   #CCT_Prepare
      lda   <soundPath
      os9   I$SetStt
      lbcs  CCT_OPEN_ERROR
      clra
      clrb
      std   <songTick
      std   <samplesLeft
      std   blockTick,U
      std   <lastEvent
      std   <eventValue
      std   <queueNext
      rts
CCT_OPEN_ERROR
      stb   <soundError
      leax  strSoundOpen,PCR
      lbsr  PRINT_STR_OS9
      lbra  CCT_LOAD_ERROR

; ------------------------------
; Error output section
; ------------------------------
CCT_LoadFailed
      ldu   <uRegImage
      rts

UNKNOWN_ERROR_EXIT
      lbsr CCT_LoadFailed
      leax  strErrorUnknown,PCR
      lbsr  PRINT_STR_OS9
      bra   CCT_LOAD_ERROR

PARAM_ERROR_EXIT
      leax  strErrorParams,PCR
      lbsr  PRINT_STR_OS9
      lbra  EXIT_TO_OS9 

CCT_BadRepeat
      leax  strErrorNoWait,PCR
      bra   CCT_DecodeError
UNEXPECTED_END_ERROR_EXIT
      leax  strErrorSuddenEnd,PCR
CCT_DecodeError
      ; All three chips share the same stop path. Keep the reason
      ; in playError so a pending BREAK survives a failed remap.
      stx   <playError
      lbra  PLAY_DONE_RESET_STATES

; I$Seek may have left a file offset in U. CCT_LoadFailed restores
; the data pointer. Keep B from the failing call for Shell.
READ_ERROR_EXIT
      leax  strErrorRead,PCR
      bra   CCT_FileFailure

; A failed map leaves no song address to clear. The driver still
; owns the physical block. EndSong returns it with the rest.
CCT_MapError
      leax  strMapError,PCR
      bra   CCT_FileFailure
CCT_TagError
      tstb                    ; no disk error when we stopped between words
      beq   CCT_LOAD_ERROR
      leax  strGD3Error,PCR
; User state. B = OS-9 status or zero for a format error. X = message.
; Save B before cleanup and printing can change it. Shell receives
; the original disk or mapping error even when BREAK also arrived.
CCT_FileFailure
      stb   <soundError
      lbsr  CCT_LoadFailed
      lbsr  PRINT_STR_OS9
      bra   CCT_LOAD_ERROR

; There are 255 song slots and a final zero. Running out of slots
; is our own memory limit. A failed CCT_SongBlock already has the
; driver's error in B. Keep that code even if EndSong succeeds.
CCT_MapFull
      ldb   #E$MemFul
RAM_ERROR_EXIT
      leax  strErrorRam,PCR
      bra   CCT_FileFailure
CCT_LOAD_ERROR
      ; A failed load always ends the playlist. Take the exit directly
      ; after releasing the song. Never replace S$Abort or S$Intrpt
      ; with a generic stop flag when a disk or mapping call fails.
      bsr   CCT_ReturnSong
      lbra  EXIT_CLOSE_ALL_PATHS

; User state. Called only after clearing the song mapping. Restore U
; from the direct page. D,X and flags scratch. Return carry clear if
; no blocks remain. On error save B and leave the driver list intact
; for last close. Neither result changes the cancellation signal.
CCT_ReturnSong
      ldu   <uRegImage
      tst   vgmBlockMap,U
      beq   CCT_SongFreed
      ldx   #0
      ldb   #CCT_EndSong
      lda   <soundPath
      os9   I$SetStt
      bcc   CCT_SongFreed
      tst   <soundError       ; preserve the first failure and the carry
      bne   CCT_ReturnFailed
      stb   <soundError
CCT_ReturnFailed
      rts
CCT_SongFreed
      clr   vgmBlockMap,U
      rts

; A directory and a missing file can both fail I$Open. Let Shell
; report the actual OS-9 error after the player closes its paths.
FILE_ERROR_EXIT
      leax  strErrorFile,PCR
      lbra  CCT_FileFailure

NO_FILENAME_ERROR_EXIT
      leax  strErrorNoFilename,PCR 
      lbsr  PRINT_STR_OS9
      lbra  EXIT_TO_OS9

INVALID_FILE_ERROR_EXIT
      lbsr CCT_LoadFailed
      leax  strErrorFileInvalid,PCR 
      lbsr  PRINT_STR_OS9
      lbra  EXIT_CLOSE_ALL_PATHS

; User state. No filename means no sound claim.
; Restore U from the direct page. I$Write can block on stdout.
; Keep Todd's best-effort output on a closed path. D/X/Y/CC are scratch.
; Both help paths leave through EXIT_TO_OS9 without reading a key.
USAGE_HELP_EXIT
	ldu 	<uRegImage
	lda 	#STDOUT 
	leax 	strUsageMsg,PCR 
	ldy 	#strUsageMsgSz 
	os9 	I$Write 
      leax  strThanksMsg,PCR
      lbsr  PRINT_STR_OS9
      lbra  EXIT_TO_OS9

FILETYPE_HELP_INFO
	ldu 	<uRegImage
	lda 	#STDOUT
	leax 	strFileTypeInfo,PCR 
	ldy  	#strFileTypeInfoSz
	os9  	I$Write 
	lbra  EXIT_TO_OS9

*******************************************************************************
* End of track, cancellation and errors
*
* Stop the clock before releasing a map. Natural EOF lets queued writes
* finish first. BREAK and malformed input skip that wait. Only a clean
* finish may advance the playlist, and the final exit releases sound.
*******************************************************************************
VGM_YM2149_END
VGM_SN76489_END
VGM_OPL_END
PLAY_DONE_RESET_STATES
      lbsr  CCT_FINISH
      ; The decoder has stopped the chip. Report the saved F$MapBlk
      ; error now, separately from reaching the end of the song data.
      ldb   <mapError
      lbne  CCT_MapError
      tst   <mappedBlock
      beq   CCT_PLAY_RESULT
      lbsr  CCT_UNMAP_BLOCK
CCT_PLAY_RESULT
      ldx   <playError
      beq   CCT_CheckStop
      lbsr  PRINT_STR_OS9
      lbra  CCT_LOAD_ERROR
CCT_CheckStop
      tst   <abortFlag
      beq   EXIT_DEALLOCATE_RAM
      leax  strPlayAborted,PCR
      lbsr  PRINT_STR_OS9
EXIT_DEALLOCATE_RAM
      lbsr  CCT_ReturnSong
      bcs   EXIT_CLOSE_ALL_PATHS

EXIT_CHECK_ABORT_FLAG
      tst   <abortFlag
      bne   EXIT_CLOSE_ALL_PATHS
EXIT_CHECK_PLAYLIST
      lda   <playlistFlag
      beq  	EXIT_PRINT_COMPLETE_MSG  	; we werent playing from a playlist so we are done 
      ; ok we are using a playlist. search for another entry
      ldx  	<playlistPtr
      clrb 
EXIT_CHECK_PLAYLIST_NEXT
      lda  	,X+
      cmpa 	#C$CR
      beq  	EXIT_CHECK_PLAYLIST_FOUND
      decb
      bne  	EXIT_CHECK_PLAYLIST_NEXT 	
      ; if we are here, something really bad went wrong so just exit
      bra  	EXIT_CLOSE_ALL_PATHS
      
EXIT_CHECK_PLAYLIST_FOUND
	; is this the final CR though and therefore no more entries?
	lda 	,X 
	beq 	EXIT_PRINT_COMPLETE_MSG  	; yep, we are all done then 
	; nope, more entries left. update ptrs and jump back up to play next track 
      stx  	<playlistPtr
      lbra  VGM_OPEN_FILE

EXIT_PRINT_COMPLETE_MSG
      leax  strPlayComplete,PCR
      lbsr  PRINT_STR_OS9
EXIT_CLOSE_ALL_PATHS
      ; check each path if they are open and close each if they are  
      lda   <playlistFilePath
      bmi   EXIT_CLOSE_ALL_PATHS_SKIP_PLAYLIST
      os9   I$Close 
      lbrn  EXIT_CLOSE_ALL_PATHS
EXIT_CLOSE_ALL_PATHS_SKIP_PLAYLIST
      lda   <songFilePath
      bmi   EXIT_CLOSE_ALL_PATHS_SKIP_SONG
      os9   I$Close 
      lbrn  EXIT_CLOSE_ALL_PATHS          ; delay 5 cycles 
EXIT_CLOSE_ALL_PATHS_SKIP_SONG
EXIT_TO_OS9
      ldu   <uRegImage
      lda   <soundPath
      bmi   CCT_ExitStatus
      os9   I$Close
      bcc   CCT_ExitStatus
      tst   <soundError       ; Close must not replace a loader error
      bne   CCT_ExitStatus
      stb   <soundError
CCT_ExitStatus
      ldb   <soundError
      os9   F$Exit

********************************************************************
* Start of Sub-routine area 
********************************************************************
; ------------------------------------------------------------------------
; Load one song block in user state. I$Read can wait for disk I/O, so
; leave interrupts enabled. The block stays allocated until the song ends.
; Entry: U = data area, Y = bytes wanted (1 to 8192), songFilePath open.
; Exit:  U restored, Y = bytes read, carry clear. D and X are changed.
;        Errors go to the loader exits. No playback starts on a failed read.
; ------------------------------------------------------------------------
CCT_READ_BLOCK
      tst   <abortFlag
      lbne  EXIT_DEALLOCATE_RAM
      leax  vgmBlockMap+255,U ; leave room for the NULL after the last block
      cmpx  <vgmBlockMapPtr
      lbls  CCT_MapFull
      ldx   <vgmBlockMapPtr
      ldb   #CCT_SongBlock    ; record ownership before returning to user state
      lda   <soundPath
      os9   I$GetStt
      lbcs  RAM_ERROR_EXIT
      stb   ,X+               ; cleanup owns the block even if mapping fails
      stx   <vgmBlockMapPtr
      clr   ,X                ; mark the end of the map with a NULL

      tfr   D,X               ; physical block number returned by F$AllRAM
      lbsr  CCT_MAP_BLOCK
      lbcs  CCT_MapError
CCT_READ_MAPPED
      ldx   <mappedBase
      lda   <songFilePath
      os9   I$Read
      pshs  CC,B,Y            ; unmap even on error, then recover the result
      lbsr  CCT_UNMAP_BLOCK
      puls  CC,B,Y
      lbcs  READ_ERROR_EXIT
      sty   <lastBlockSize    ; playback must stop before any unread bytes
      rts

; ------------------------------------------------------------------------
; Map one allocated block for loading or playback. Only one caller owns
; a mapping at a time. OS-9 records it in the process DAT, so a task
; switch restores it along with the rest of our address space.
; User state, interrupts enabled. X = physical block, mappedBlock = 0.
; Returns mappedBase and mappedBlock on success. Preserves X,Y,U, changes
; D and flags. Carry set on OS error, B = error. Abort on any failure.
; ------------------------------------------------------------------------
CCT_MAP_BLOCK
      bsr   CCT_MapLower
      bcs   CCT_MAP_EXIT
      stu   <mappedBase
      tfr   X,D
      stb   <mappedBlock
      andcc #$FE
CCT_MAP_EXIT
      ldu   <uRegImage
      rts

; Both the file reader and the queue writer need a whole 8 KiB slot.
; User state, X = physical block. Preserve X,Y. D and flags scratch.
; C clear returns the address in U. A failed map returns carry
; and B = OS error. Both callers restore U before returning.
; A failed clear cannot return to either caller.
CCT_MapLower
      ldb   #1
      os9   F$MapBlk
      bcs   CCT_MapReturn
      cmpu  #$E000
      bne   CCT_MapOK
      ; Hold the top slot so a second request cannot return it again.
      ; Only this path owns $E000. Never read or write through it.
      ldb   #1
      os9   F$MapBlk
      pshs  CC,B,U            ; save the lower address or its error
      ldu   #$E000
      bsr   CCT_ClearBlock
      puls  CC,B,U,PC         ; return the second map result
CCT_MapOK
      andcc #$FE
CCT_MapReturn
      rts

; User state, interrupts enabled. Release the logical address only.
; Preserve X,Y,U,A. B and flags scratch. Clear the ownership byte
; only on success. A failed clear never returns to the reader.
CCT_UNMAP_BLOCK
      ldu   <mappedBase
      bsr   CCT_ClearBlock
      ldu   <uRegImage
      clr   <mappedBlock
      rts

; User state. U = one mapped address, interrupts enabled.
; Preserve A,X,Y,U on success. On error B is the OS-9 exit status.
; This applies to the song, the borrowed queue and the temporary
; $E000 mapping. Two addresses can still refer to the same block.
CCT_ClearBlock
      ldb   #1
      os9   F$ClrBlk
      bcs   CCT_UnmapFailed
      rts

; Stop sound now, but do not publish, call EndSong or close /cctq
; here. The decoder could still reach the block through its DAT.
; Keep both allocation lists with the driver until F$Exit closes
; the owner's path. Shutdown can then release every block because
; this process will never run user code again. No retry or return.
CCT_UnmapFailed
      ldu   <uRegImage
      tst   <soundError
      bne   CCT_UnmapStop
      stb   <soundError
CCT_UnmapStop
      ldx   #0
      ldb   #CCT_Stop
      lda   <soundPath
      os9   I$SetStt          ; last close also stops a failed request
      leax  strUnmapError,PCR
      lbsr  PRINT_STR_OS9
      lbra  CCT_ExitStatus      ; preserve the first OS-9 error

*******************************************************************************
* Probing and resetting the OPL chip
*
* Only these startup transactions touch the MPI in the user process.
* Save CC before CCT_SELECT and restore it after CCT_RELEASE. The long
* settling delay happens with the slot returned and interrupts enabled.
* A is scratch on release. X,Y,U,B survive. The driver owns song writes.
*******************************************************************************
CCT_SELECT
      orcc  #$50
      pshs  A
      lda   >mpi_reg
      sta   <prevMPI
      anda  #$F0
      ora   <playSlot
      sta   >mpi_reg
      puls  A,PC
CCT_RELEASE
      lda   <prevMPI
      sta   >mpi_reg
      rts

; User state, playSlot = OPL. One reset read with the slot selected.
; Return the bus and restore CC before the settling delay. Changes A.
OPL_RESET
      pshs  CC
      bsr   CCT_SELECT
      lbrn  OPL_RESET
      lbrn  OPL_RESET
      lbrn  OPL_RESET
      lda   >ymf_reset
      bsr   CCT_RELEASE
      puls  CC
      lbra  BURN_CYCLES

SIGNAL_HANDLER
      cmpb  #S$Intrpt
      beq   SIGNAL_HANDLER_ABORT
      cmpb  #S$Abort
      beq   SIGNAL_HANDLER_ABORT
CCT_IgnoreSignal
      rti 

SIGNAL_HANDLER_ABORT
      ; F$Icpt supplies U and the signal in B. DP can differ.
      ; Latch BREAK or interrupt here. The decoder can safely unmap and
      ; close its paths once the interrupted operation returns.
      stb   abortFlag,U
      rti

; ----------------------------------------
; convert coco ASCII text to regular ASCII
; Entry: A = coco ascii character 
; Exit: A = standard ascii equivalent character 
; ----------------------------------------
CONVERT_COCO_ASCII
      cmpa  #$60
      blo   CONVERT_COCO_ASCII_CHECK_NEXT
      suba  #$40
      rts

CONVERT_COCO_ASCII_CHECK_NEXT
      cmpa  #$20
      bhs   CONVERT_COCO_ASCII_SKIP
      adda  #$40
CONVERT_COCO_ASCII_SKIP
      rts

; ------------------------------------------------------
; Print a NULL terminated string of characters to STDOUT
; (Max 256 characters not including NULL)
; Entry: X = pointer to NULL terminated string 
; ------------------------------------------------------
PRINT_STR_OS9
      pshs  Y,X,D 

      ; first find length 
      clrb
PRINT_STR_OS9_NEXT
      lda   ,X+
      beq   PRINT_STR_OS9_FOUND_LENGTH
      incb 
      bne   PRINT_STR_OS9_NEXT
      ; string is over 256 chars so print just those and return 
      ldy   #256
      bra   PRINT_STR_OS9_SKIP_LENGTH

PRINT_STR_OS9_FOUND_LENGTH
      clra 
      tfr   D,Y         ; move character count to Y for I$Write syscall 
PRINT_STR_OS9_SKIP_LENGTH
      lda   #STDOUT
      ldx   2,S         ; grab original value from stack 
      os9   I$Write
      nop 
      nop 

      puls  D,X,Y,PC 

; --------------------------------
; do a CR+LF for a new line 
; --------------------------------
PRINT_NEWLINE_OS9
      pshs  Y,X,D 
      lda   #STDOUT
      ldy   #2
      leax  strNewLine,PCR 
      os9   I$Write
      puls  D,X,Y,PC 

; -------------------------------------------------------------------------
; print either single file "loading" message or playlist file entry loading
; message. The playlist stays in memory after its file is closed.
; -------------------------------------------------------------------------
PRINT_LOADING_MSG
      pshs  Y,X,D 

      ldb   <playlistFlag
      beq   PRINT_LOADING_MSG_SINGLE_FILE
      ; if here, playlist mode. display "loading track x of x ..." msg 
      leax  strLoadingPLS,PCR 
      lbsr  PRINT_STR_OS9
      ldb   <playlistCurTrack
      incb 
      stb   <playlistCurTrack
      leax  strNumeric,U 
      lbsr  CONVERT_BYTE_DEC  
      lbsr  PRINT_STR_OS9           ; print current track number 
      leax  strOf,PCR
      lbsr  PRINT_STR_OS9           ; print " of "
      ldb   <playlistTotal
      leax  strNumeric,U
      lbsr  CONVERT_BYTE_DEC
      lbsr  PRINT_STR_OS9
      leax  strDots,PCR 
      lbsr  PRINT_STR_OS9           ; print "... "
      bra   PRINT_LOADING_MSG_FILENAME

PRINT_LOADING_MSG_SINGLE_FILE
      leax  strLoading,PCR
      lbsr  PRINT_STR_OS9

PRINT_LOADING_MSG_FILENAME
      ldx   <filenamePtr
      lda   #STDOUT 
      ldy   #256        ; max 256 chars 
      os9   I$WritLn

      puls  D,X,Y,PC 

;---------------------------------
; convert to uppercase 
; Entry: A = character to be converted 
; Exit: A = converted character 
; --------------------------------
CONVERT_UPPERCASE
      ; check and/or convert lowercase to uppercase
      cmpa  #$61        ; $61 is "a"
      blo   CONVERT_UPPERCASE_NO_CONVERSION
      cmpa  #$7A  ; $7A is "z"
      bhi   CONVERT_UPPERCASE_NO_CONVERSION
      suba  #$20  ; convert from lowercase to uppercase 
CONVERT_UPPERCASE_NO_CONVERSION
      rts 

;----------------------------------------------------
; convert both A and B registers to uppercase at once 
; Entry: A and B = characters to be converted 
; Exit: A and B = converted characters 
; ---------------------------------------------------
CONVERT_UPPERCASE_WORD
      ; check and/or convert lowercase to uppercase
      cmpa  #$61        ; $61 is "a"
      blo   CONVERT_UPPERCASE_WORD_NO_CONVERSION_A
      cmpa  #$7A  ; $7A is "z"
      bhi   CONVERT_UPPERCASE_WORD_NO_CONVERSION_A
      suba  #$20  ; convert from lowercase to uppercase 
CONVERT_UPPERCASE_WORD_NO_CONVERSION_A
      ; check and/or convert lowercase to uppercase
      cmpb  #$61        ; $61 is "a"
      blo   CONVERT_UPPERCASE_WORD_NO_CONVERSION_B
      cmpb  #$7A  ; $7A is "z"
      bhi   CONVERT_UPPERCASE_WORD_NO_CONVERSION_B
      subb  #$20  ; convert from lowercase to uppercase 
CONVERT_UPPERCASE_WORD_NO_CONVERSION_B
      rts 

; --------------------------------
; wait awhile 
; --------------------------------
BURN_CYCLES
      pshs  X,D 
      ldx   #$8000
BURN_CYCLES_LOOP
      leax  -1,X              ; 5 cycles 
      bne   BURN_CYCLES_LOOP  ; 3 cycles 
      puls  D,X,PC 

; ----------------------------------------------------------
; use officially documented routine used for detecting adlib
; to detect whether or not MMMPI/OPL chip is connected
; Carry clear on positive detection, set if none found 
; ----------------------------------------------------------
DETECT_OPL_CHIP
      pshs  U,Y,X,D,CC 

      lda   <mpiOPL
      sta   <playSlot
      lbsr  OPL_RESET
      lsr   ,S                ; shift carry flag out of saved CC
      ; Keep the two status reads and the 42-count timer test together.
      lbsr  CCT_SELECT
      lda   #4
      ldb   #$60
      sta   >ymf_rsel_0
      lbrn  DETECT_OPL_CHIP 	; delay for registers to settle 
      lbrn  DETECT_OPL_CHIP 	; delay for registers to settle 
      stb   >ymf_data_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP

      lda   #4
      ldb   #$80
      sta   >ymf_rsel_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP 
      stb   >ymf_data_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP

      ldb   >ymf_status
      andb  #%11100000        ; only the first 3 bits are valid so mask out the rest in case of intermittent bad bits 
      stb   <u16Value         ; store first result in high byte of u16Value 

      lda   #2
      ldb   #$FF
      sta   >ymf_rsel_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP
      stb   >ymf_data_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP 

      lda   #4
      ldb   #$21
      sta   >ymf_rsel_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP
      stb   >ymf_data_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP

      ; wait AT LEAST 80 microseconds
      ;ldb   #35
      ldb  	#42
DETECT_OPL_CHIP_WAIT_LOOP
      decb 
      bne   DETECT_OPL_CHIP_WAIT_LOOP

      ldb   >ymf_status 
      andb  #%11100000        ; only the first 3 bits are valid so mask out the rest in case of intermittent bad bits 
      stb   <u16Value+1       ; store second result in low byte of u16Value
 
      ; reset timers and IRQs regardless
      lda   #4
      ldb   #$60
      sta   >ymf_rsel_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP
      stb   >ymf_data_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP

      lda 	#4
      ldb   #$80
      sta   >ymf_rsel_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP
      stb   >ymf_data_0
      lbrn  DETECT_OPL_CHIP
      lbrn  DETECT_OPL_CHIP

      lbsr  CCT_RELEASE

      ; check our results and return
      ldd   <u16Value
      cmpd  #$00C0 
      beq   DETECT_OPL_CHIP_SUCCESS  	; carry flag should already be clear if equal
      ; if here, it failed to detect an OPL chip/MMMPI 
      orcc  #1
DETECT_OPL_CHIP_SUCCESS
      rol  	,S  			; rotate result in carry flag into CC on the stack before returning
      puls  CC,D,X,Y,U,PC 

; ---------------------------------------
; scan for another flag parameter 
; Entry: X = pointing to string to search 
; Exit: on success, carry clear, X is pointing to the flag character returned 
;       on fail, carry set, X is pointer to first non-space char 
; ---------------------------------------
SEARCH_PARAMETER_FLAG
      pshs  A

      lbsr  SEARCH_NEXT_NONSPACE
      lda   ,X+
      cmpa  #'-'
      bne   SEARCH_PARAMETER_FLAG_NONE
      andcc #$FE        ; carry clear success
      puls  A,PC              

SEARCH_PARAMETER_FLAG_NONE
      leax  -1,X        ; undo auto-increment 
      orcc  #1          ; not found 
      puls  A,PC 
       
; -------------------------------------------------------
; scan for the next non-space character 
; Entry: X = pointing to area of string to search through 
; Exit: on success, carry clear, X points to the first non-space character 
;       on fail, carry set, X is restored to original value 
; -------------------------------------------------------
SEARCH_NEXT_NONSPACE
      pshs  X,D 

      clrb 
SEARCH_NEXT_NONSPACE_NEXT
      lda   ,X+
      cmpa  #$20
      bne   SEARCH_NEXT_NONSPACE_DONE
      decb 
      bne   SEARCH_NEXT_NONSPACE_NEXT
      ; never found a non-space character within 256 bytes 
      orcc  #1
      puls  D,X,PC            ; restore everything and return 

SEARCH_NEXT_NONSPACE_DONE      
      leax  -1,X              ; reverse the auto-increment
      puls  D 
      leas  2,S               ; skip X on the stack 
      andcc #$FE              ; carry clear on success 
      rts                     ; return with X pointing to non-space character 

; --------------------------------------------------------------------------------
; User state. Copy from X to Y through the first NUL. Preserve D and X.
; Caller provides room for the string including its NUL. The 256-byte
; scan limit catches a missing NUL. It cannot check destination size.
; C clear: Y points at the NUL so the next copy can append there.
; C set: no NUL in 256 bytes. Y points past the last byte copied.
; --------------------------------------------------------------------------------
STRING_COPY_RAW
	pshs 	X,D 
	clrb 
STRING_COPY_RAW_NEXT
	lda 	,X+
	sta 	,Y+
	beq 	STRING_COPY_RAW_DONE
	decb 
	bne 	STRING_COPY_RAW_NEXT
	coma 	; set carry for error 
	puls 	D,X,PC 

STRING_COPY_RAW_DONE
	leay 	-1,Y 		; undo auto-increment 
	andcc #$FE             ; STA leaves carry unchanged
	puls 	D,X,PC 

; -----------------------------
; convert 8-bit binary value to ascii decimal
; Entry: B = value to be printed in decimal ASCII 
;        X = destination to write result 
; --------------------------------
CONVERT_BYTE_DEC
      pshs  Y,X,D 

      ldy   #$0000      ; use Y as flag to tell if we need to ignore leading zeros
      clra 
CONVERT_BYTE_DEC_INC_100S
      subb  #100 
      blo   CONVERT_BYTE_DEC_JUMP_10S
      inca 
      leay  1,Y
      bra   CONVERT_BYTE_DEC_INC_100S
CONVERT_BYTE_DEC_JUMP_10S
      cmpy  #$0000
      beq   CONVERT_BYTE_DEC_SKIP_100S
      adda  #$30  ; the magic ASCII number 
      sta   ,X+
CONVERT_BYTE_DEC_SKIP_100S
      clra        ; reset counter
      addb  #100
CONVERT_BYTE_DEC_INC_10S
      subb  #10
      blo   CONVERT_BYTE_DEC_JUMP_1S 
      inca 
      leay  1,Y   
      bra   CONVERT_BYTE_DEC_INC_10S
CONVERT_BYTE_DEC_JUMP_1S
      cmpy  #$0000
      beq   CONVERT_BYTE_DEC_SKIP_10S
      adda  #$30
      sta   ,X+
CONVERT_BYTE_DEC_SKIP_10S
      addb  #$3A  ; $30 ASCII '0' + 10 from previous subtraction 
      stb   ,X+

      clr   ,X          ; NULL temrinator 

      puls  D,X,Y,PC

; --------------------------------------------------------
; convert 32 bit value to comma delimited decimal number 
; Entry: X = pointer to 32 bit value to convert
; Exit:  X = pointer to start position in strNumeric where
; 	   ascii result is stored with leading zeros removed
; --------------------------------------------------------
CONVERT_BINARY32_DECIMAL
	pshs 	Y,D 

	ldd 	,X 
	std 	u32Value,U 
	ldd 	2,X 
	std 	u32Value+2,U 

	ldd 	#"0,"
	std 	<strNumeric 
	ldd 	#"00"
	std 	<strNumeric+2
	ldd 	#"0,"
	std 	<strNumeric+4
	ldd 	#"00"
	std 	<strNumeric+6
	ldd 	#"0,"
	std 	<strNumeric+8
	ldd 	#"00"
	std 	<strNumeric+10
	ldd 	#$3000
	std 	<strNumeric+12

	leax 	u32Value,U 
	leay 	bin32dec1B,PCR 
CONVERT_BINARY32_DECIMAL_NEXT_1B
	lbsr 	SUBTRACT_32BIT
	bcs 	CONVERT_BINARY32_DECIMAL_DO_100M
	inc 	<strNumeric
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_1B
CONVERT_BINARY32_DECIMAL_DO_100M
	lbsr 	ADD_32BIT
	leay 	bin32dec100M,PCR 
CONVERT_BINARY32_DECIMAL_NEXT_100M
	lbsr 	SUBTRACT_32BIT
	bcs 	CONVERT_BINARY32_DECIMAL_DO_10M
	inc 	<strNumeric+2
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_100M
CONVERT_BINARY32_DECIMAL_DO_10M
	lbsr 	ADD_32BIT
	leay 	bin32dec10M,PCR 
CONVERT_BINARY32_DECIMAL_NEXT_10M
	lbsr 	SUBTRACT_32BIT
	bcs 	CONVERT_BINARY32_DECIMAL_DO_1M
	inc 	<strNumeric+3
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_10M
CONVERT_BINARY32_DECIMAL_DO_1M
	lbsr 	ADD_32BIT
	leay 	bin32dec1M,PCR 
CONVERT_BINARY32_DECIMAL_NEXT_1M
	lbsr 	SUBTRACT_32BIT
	bcs 	CONVERT_BINARY32_DECIMAL_DO_100K
	inc 	<strNumeric+4
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_1M
CONVERT_BINARY32_DECIMAL_DO_100K
	lbsr 	ADD_32BIT
	leay 	bin32dec100K,PCR 
CONVERT_BINARY32_DECIMAL_NEXT_100K
	lbsr 	SUBTRACT_32BIT
	bcs 	CONVERT_BINARY32_DECIMAL_DO_10K
	inc 	<strNumeric+6
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_100K
CONVERT_BINARY32_DECIMAL_DO_10K
	lbsr 	ADD_32BIT
	leay 	bin32dec10K,PCR 
CONVERT_BINARY32_DECIMAL_NEXT_10K
	lbsr 	SUBTRACT_32BIT
	bcs 	CONVERT_BINARY32_DECIMAL_DO_1K
	inc 	<strNumeric+7
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_10K
CONVERT_BINARY32_DECIMAL_DO_1K
	lbsr 	ADD_32BIT
	ldd 	u32Value+2,U 
CONVERT_BINARY32_DECIMAL_NEXT_1K
	subd 	#1000
	bcs 	CONVERT_BINARY32_DECIMAL_DO_100
	inc 	<strNumeric+8
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_1K
CONVERT_BINARY32_DECIMAL_DO_100
	addd 	#1000
CONVERT_BINARY32_DECIMAL_NEXT_100
	subd 	#100
	bcs 	CONVERT_BINARY32_DECIMAL_DO_10
	inc 	<strNumeric+10
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_100
CONVERT_BINARY32_DECIMAL_DO_10
	addd 	#100
CONVERT_BINARY32_DECIMAL_NEXT_10
	subd 	#10
	bcs 	CONVERT_BINARY32_DECIMAL_DO_1
	inc 	<strNumeric+11
	bra 	CONVERT_BINARY32_DECIMAL_NEXT_10
CONVERT_BINARY32_DECIMAL_DO_1
	addd 	#10
	addb 	#$30
	stb 	<strNumeric+12

	; move pointer to eliminate leading zeroes 
	ldy 	2,S 		; get Y back from the stack 
	leax 	strNumeric,U 
CONVERT_BINARY32_DECIMAL_SKIP_COMMA
	lda 	,X+
	beq 	CONVERT_BINARY32_DECIMAL_ZERO_RESULT
	cmpa 	#','
	beq 	CONVERT_BINARY32_DECIMAL_SKIP_COMMA
	cmpa 	#$30
	bne 	CONVERT_BINARY32_DECIMAL_FOUND
	bra 	CONVERT_BINARY32_DECIMAL_SKIP_COMMA
CONVERT_BINARY32_DECIMAL_ZERO_RESULT
	leax 	-1,X 
CONVERT_BINARY32_DECIMAL_FOUND
	leax 	-1,X

	puls 	D,Y,PC 

; ------------------------------------------------------------------------------
; User state. U = player data. Take ownership of playlistFilePath
; after CCT_IsPlaylist checks the header. Close it on every exit.
; Return carry clear with 1..255 CR-terminated paths and playlistPtr
; reset. Carry set gives X = diagnostic and B = OS error (zero for
; a rejected list). On cancellation check abortFlag before using X.
; Preserve U. D,X,Y and other flags scratch. Disk calls may block.
; ------------------------------------------------------------------------------
LOAD_PLAYLIST_ENTRIES
      lda   <playlistFilePath
      ldx   #0
      ldu   #strPlaylistSz
      os9   I$Seek
      ldu   <uRegImage
      lbcs  LOAD_PLAYLIST_ENTRIES_ERROR

      leay  playlistBuffer,U
      sty   <playlistPtr
      ldd   #0
      std   <playlistByteTotal
      sta   <playlistTotal
LOAD_PLAYLIST_ENTRIES_NEXT
      lbsr  PlaylistRead
      lbcs  LOAD_PLAYLIST_ENTRIES_CHECK_FOR_ERROR
      lda   ,X
      cmpa  #'#
      bne   PlaylistPath
      ; A long comment can span reads. Never pack its tail as a song.
PlaylistComment
      cmpy  #255
      bne   LOAD_PLAYLIST_ENTRIES_NEXT
      lda   254,X
      cmpa  #13
      beq   LOAD_PLAYLIST_ENTRIES_NEXT
      lbsr  PlaylistRead
      bcc   PlaylistComment
      lbra  LOAD_PLAYLIST_ENTRIES_CHECK_FOR_ERROR

PlaylistPath
      ; X = first byte, Y = bytes read (1..255). A full read without
      ; CR could be part of a longer line. Never open just its prefix.
      tfr   Y,D
      leay  D,X
      lda   -1,Y
      cmpa  #13
      beq   PlaylistTrim
      cmpb  #255
      lbeq  PlaylistLong
      bra   PlaylistTail       ; short final line without CR
PlaylistTrim
      leay  -1,Y
      decb
      beq   LOAD_PLAYLIST_ENTRIES_NEXT
PlaylistTail
      ; Trim spaces and tabs before counting or expanding the name.
      ; B counts path bytes. Y points just past the last one.
      lda   -1,Y
      cmpa  #32
      beq   PlaylistTrim
      cmpa  #9
      beq   PlaylistTrim
      lda   #13
      sta   ,Y
      ; Keep the original count and X for packing. A NUL ends the
      ; packed list. Bit 7 can end an OS-9 name even before its CR.
      pshs  B,X
PlaylistCheckByte
      lda   ,X+
      beq   PlaylistNul
      bmi   PlaylistNameError
      cmpa  #32
      bls   PlaylistSpace
      decb
      bne   PlaylistCheckByte

      bra   PlaylistParse

PlaylistNameError
      leax  strListName,PCR
      bra   PlaylistBadByte
PlaylistSpace
      leax  strListSpace,PCR
      bra   PlaylistBadByte
PlaylistNul
      leax  strListNul,PCR
PlaylistBadByte
      leas  3,S               ; discard saved count and line address
      lbra  PlaylistInvalid

PlaylistParse
      ; I$Open can accept just "song.vgm" from "song.vgm,junk".
      ; Ask the same parser as RBF where each name ends. Only a
      ; slash or our final CR may follow. No path is opened here.
      ldx   1,S
      lda   ,X
      cmpa  #'/
      bne   PlaylistName
PlaylistSlash
      leax  1,X
      lda   ,X
      cmpa  #'/               ; F$PrsNam would skip another slash
      beq   PlaylistNameError
PlaylistName
      os9   F$PrsNam          ; B = length, Y = delimiter address
      bcs   PlaylistDots
      cmpb  #DIR.FD-DIR.NM    ; one RBF directory name
      bhi   PlaylistNameError
      tfr   Y,X
      bra   PlaylistDelimiter
PlaylistDots
      ; RBF also recognizes runs of dots as directory references.
      lda   ,X+
      cmpa  #'.
      bne   PlaylistNameError
      lda   ,X
      cmpa  #'.
      beq   PlaylistDots
PlaylistDelimiter
      lda   ,X
      cmpa  #'/
      beq   PlaylistSlash
      cmpa  #13
      bne   PlaylistNameError
      puls  B,X
      incb                    ; packed length includes the CR
      clra
      tfr   D,Y
PlaylistCount
      ; Check both limits before copying. A short path can exhaust
      ; the entry counter before the buffer fills.
      lda   <playlistTotal
      cmpa  #255
      beq   PlaylistFull
      tfr   Y,D
      addd  <playlistByteTotal
      cmpd  #playlist_buffer_sz
      bhi   PlaylistFull
      std   <playlistByteTotal
      tfr   Y,D
      ldy   <playlistPtr
LOAD_PLAYLIST_ENTRIES_COPY_NEXT
      lda   ,X+
      sta   ,Y+
      decb
      bne   LOAD_PLAYLIST_ENTRIES_COPY_NEXT
      sty   <playlistPtr
      clr   ,Y                 ; spare byte even when all 1024 are used
      inc   <playlistTotal
      lbra  LOAD_PLAYLIST_ENTRIES_NEXT

; Comment and blank lines consume no path space. Check BREAK before
; every read so even a one-song list cannot keep us scanning for seconds.
; Return X = buffer, Y = count or carry set and B = error
; (zero if a signal stopped the scan between reads).
PlaylistRead
      tst   <abortFlag
      bne   PlaylistCancelled
      lda   <playlistFilePath
      leax  vgmDataBuffer,U
      ldy   #255
      os9   I$ReadLn
      rts
PlaylistCancelled
      clrb
      orcc  #1
      rts

LOAD_PLAYLIST_ENTRIES_CHECK_FOR_ERROR
      cmpb  #E$EOF
      beq   LOAD_PLAYLIST_ENTRIES_DONE
LOAD_PLAYLIST_ENTRIES_ERROR
      leax  strListRead,PCR
      bra   PlaylistError
PlaylistLong
      leax  strListLong,PCR
      bra   PlaylistInvalid
PlaylistFull
      leax  strErrorPlaylistFull,PCR
      bra   PlaylistInvalid
LOAD_PLAYLIST_ENTRIES_DONE
      leax  strListEmpty,PCR
      tst   <playlistTotal
      beq   PlaylistInvalid
      leay  playlistBuffer,U
      sty   <playlistPtr
      andcc #$FE
      bra   PlaylistClose
PlaylistInvalid
      clrb
PlaylistError
      orcc  #1
PlaylistClose
      pshs  CC,B,X
      lda   <playlistFilePath
      os9   I$Close
      lda   #$FF
      sta   <playlistFilePath
      puls  CC,B,X,PC

; --------------------------------
; check a 32 bit value to see if it's 0 
; Entry: X = pointer to 32 bit value (will be in "intel" little endian order)
; Exit: zero flag is set if 32bit value is all 0's, zero flag is clear otherwise 
; ----------------------------------
CHECK_FOR_32BIT_ZERO
      pshs  D 
      ldd   ,X 
      bne   CHECK_FOR_32BIT_ZERO_NOPE
      ldd   2,X 
CHECK_FOR_32BIT_ZERO_NOPE
      puls  D,PC 


; -----------------------------------
; compare two 32 bit numbers 
; -----------------------------------
COMPARE_32BIT
      pshs  D
      ldd   2,X 
      subd  2,Y 
      std  	<u32Value+2
      ldd   ,X 
      sbcb  1,Y 
      sbca  ,Y 
      std  	<u32Value
  
      ; carry should be set properly now from subtract, now make sure zero flag works too
      ;ldd   <u32Value	; not needed cuz previous instruction was STD which already sets the Z and N flags 
      bne   COMPARE_32BIT_NOT_ZERO
      ldd   <u32Value+2
      andcc #%11110111 
COMPARE_32BIT_NOT_ZERO
      puls  D,PC 

; -----------------------------------
; 32 bit subtraction 
; -----------------------------------
SUBTRACT_32BIT
      pshs  D
      ldd   2,X 
      subd  2,Y 
      std   2,X 
      ldd   ,X 
      sbcb  1,Y 
      sbca  ,Y 
      std   ,X 

      ; carry should be set properly now from subtract, now make sure zero flag works too
      ;ldd   ,X   ; not needed cuz previous instruction was STD ,X which already sets the Z and N flags 
      bne   SUBTRACT_32BIT_NOT_ZERO
      ldd   2,X
      andcc #%11110111 
SUBTRACT_32BIT_NOT_ZERO
      puls  D,PC 


 ;----------------------------------
 ; 32 bit addition 
 ; ---------------------------------
ADD_32BIT
      pshs  D 
      ldd   2,X 
      addd  2,Y 
      std   2,X 
      ldd   ,X 
      adcb  1,Y 
      adca  ,Y 
      std   ,X 

      bne   ADD_32BIT_NOT_ZERO
      ldd   2,X 
      andcc #%11110111
ADD_32BIT_NOT_ZERO
      puls  D,PC 

*******************************************************************************
* Extract GD3 tag info from VGM file
*
* User state. U = player data, songFilePath positioned at GD3.
* Disk reads can block. Preserve X,Y,U. D scratch. Carry set returns
* B = OS error, E$EOF for truncation or E$Read for malformed data.
* B = 0 with carry set means the caller should honor cancellation.
* The caller still owns the file and stops the load on any error.
*******************************************************************************
EXTRACT_GD3_TAG_INFO
      pshs  X,Y
      lda   <songFilePath
      ldy   #12
      leax  vgmDataBuffer,U
      os9   I$Read
      lbcs  EXTRACT_GD3_TAG_INFO_ERROR
      cmpy  #12
      lbne  CCT_TagShort
      ldd   ,X
      cmpd  #"Gd"
      lbne  CCT_TagInvalid
      ldd   2,X
      cmpd  #"3 "
      lbne  CCT_TagInvalid

      ; Reuse the verified header space for the native byte count.
      ; A UTF-16 word cannot straddle the declared end of this tag.
      leay  ,X
      leax  8,X
      lbsr  CCT_VGMOffset
      ldb   3,X
      bitb  #1
      lbne  CCT_TagInvalid
      leay  gd3TagSize,U
      lbsr  COMPARE_32BIT
      lbhi  CCT_TagShort
      ldd   ,X
      std   ,Y
      ldd   2,X
      std   2,Y

      leay  gd3TagTrackName,U
      bsr   CCT_TagPair
      bcs   EXTRACT_GD3_TAG_INFO_ERROR

      leay  gd3TagGameName,U
      bsr   CCT_TagPair
      bcs   EXTRACT_GD3_TAG_INFO_ERROR

      leay  gd3TagSystemName,U
      bsr   CCT_TagPair
      bcs   EXTRACT_GD3_TAG_INFO_ERROR

      leay  gd3TagAuthorName,U
      bsr   CCT_TagPair
      bcs   EXTRACT_GD3_TAG_INFO_ERROR

      leay  gd3TagReleaseDate,U
      ldx   #GD3_Date-3
      lbsr  EXTRACT_GD3_TAG_INFO_COPY_STRING
      bcs   EXTRACT_GD3_TAG_INFO_ERROR

      leay  gd3TagMadeByName,U
      ldx   #GD3_Text-3
      lbsr  EXTRACT_GD3_TAG_INFO_COPY_STRING
      bcs   EXTRACT_GD3_TAG_INFO_ERROR

      leay  gd3TagNotes,U
      ldx   #GD3_Text-3
      lbsr  EXTRACT_GD3_TAG_INFO_COPY_STRING
      bcs   EXTRACT_GD3_TAG_INFO_ERROR

EXTRACT_GD3_TAG_INFO_EOF
      andcc #$FE
      puls  X,Y,PC
CCT_TagInvalid
      ldb   #E$Read
      bra   EXTRACT_GD3_TAG_INFO_ERROR
CCT_TagShort
      ldb   #E$EOF
EXTRACT_GD3_TAG_INFO_ERROR
      orcc  #1
      puls  X,Y,PC

; User state. Reserve a complete word before doing disk I/O. Even
; a successful I$Read can return one byte. Never reuse a stale byte.
; Preserve X,Y,U. Carry clear returns D in file order, Z for NUL.
; Both copy and skip use this reader. Carry set returns B = error.
; Check between reads, including discarded text. A long Notes field
; may continue for seconds after the visible buffer fills. Return
; carry with B = 0 for cancellation, leaving the signal in abortFlag.
EXTRACT_GD3_TAG_INFO_READ_WORD
      tst   <abortFlag
      beq   CCT_TagRead
      clrb
      orcc  #1
      rts
CCT_TagRead
      pshs  X,Y
      leax  gd3TagSize,U
      leay  gd3TagWordConst,PCR
      lbsr  SUBTRACT_32BIT
      bcs   CCT_TagShort
      lda   <songFilePath
      ldy   #2
      leax  u16Value,U
      os9   I$Read
      bcs   EXTRACT_GD3_TAG_INFO_ERROR
      cmpy  #2
      bne   CCT_TagShort
      ldd   <u16Value
      puls  X,Y,PC

; Title, game, system and author each have a second, Japanese
; string. Skip it only after the first field was read successfully.
; Same contract as COPY_STRING below, with a fixed text capacity.
CCT_TagPair
      ldx   #GD3_Text-3
      bsr   EXTRACT_GD3_TAG_INFO_COPY_STRING
      bcs   CCT_ScanDone
      bra   EXTRACT_GD3_TAG_INFO_SCAN_NULL

; User state. Y = field, X = space left before the final CR/LF/NUL.
; Preserve Y,U. D,X scratch. Return carry/B from any failed read.
; Truncate the displayed text only. Read through the terminator so
; the next field always starts at the right word in the file.
EXTRACT_GD3_TAG_INFO_COPY_STRING
      pshs  Y
CCT_TagNext
      bsr   EXTRACT_GD3_TAG_INFO_READ_WORD
      bcs   CCT_TagReturn
      beq   CCT_TagDone
      cmpx  #0
      beq   CCT_TagFull
      cmpd  #$0A00
      beq   CCT_TagNewline
      sta   ,Y+
      leax  -1,X
      bra   CCT_TagNext
CCT_TagNewline
      cmpx  #2                ; never store half a CR/LF pair
      blo   CCT_TagFull
      ldd   #cr_lf
      std   ,Y++
      leax  -2,X
      bra   CCT_TagNext
CCT_TagFull
      bsr   EXTRACT_GD3_TAG_INFO_SCAN_NULL
      bcs   CCT_TagReturn
CCT_TagDone
      cmpy  ,S
      beq   CCT_TagEmpty
      ldd   #cr_lf
      std   ,Y++
CCT_TagEmpty
      clr   ,Y                ; only a complete field returns carry clear
CCT_TagReturn
      puls  Y,PC

; Skip a Japanese field or a clipped suffix. Preserve X,Y,U.
; D scratch. Carry set returns the same error as a displayed field.
EXTRACT_GD3_TAG_INFO_SCAN_NULL
      bsr   EXTRACT_GD3_TAG_INFO_READ_WORD
      bcs   CCT_ScanDone
      bne   EXTRACT_GD3_TAG_INFO_SCAN_NULL
CCT_ScanDone
      rts

* end of GD3 tag extracting code 
*******************************************************************************
; -----------------------------------------------
; print the vgm tag info to the screen 
; Entry: None 
; -----------------------------------------------
GD3_PRINT_TAG
      pshs  U,X,D 

      ldu   <uRegImage

      lbsr  PRINT_NEWLINE_OS9

      ; check if we have valid tag info 
      lda   gd3TagFlag,U
      bne   GD3_PRINT_TAG_PRESENT
      leax  strGD3none,PCR 
      lbsr  PRINT_STR_OS9
      lbra  GD3_PRINT_TAG_EXIT

GD3_PRINT_TAG_PRESENT
      ; print out the vgm gd3 tag info 
      ; track title 
      ldb   gd3TagTrackName,U
      beq   GD3_SKIP_TRACK
      leax  gd3TagTrackLabel,PCR 
      lbsr  PRINT_STR_OS9
      leax  gd3TagTrackName,U 
      lbsr  PRINT_STR_OS9
GD3_SKIP_TRACK
      ldb   gd3TagGameName,U 
      beq   GD3_SKIP_GAME
      leax  gd3TagGameLabel,PCR 
      lbsr  PRINT_STR_OS9
      leax  gd3TagGameName,U 
      lbsr  PRINT_STR_OS9
GD3_SKIP_GAME
      ldb   gd3TagSystemName,U 
      beq   GD3_SKIP_SYSTEM
      leax  gd3TagSystemLabel,PCR 
      lbsr  PRINT_STR_OS9
      leax  gd3TagSystemName,U 
      lbsr  PRINT_STR_OS9
GD3_SKIP_SYSTEM
      ldb   gd3TagAuthorName,U 
      beq   GD3_SKIP_AUTHOR
      leax  gd3TagAuthorLabel,PCR 
      lbsr  PRINT_STR_OS9
      leax  gd3TagAuthorName,U 
      lbsr  PRINT_STR_OS9
GD3_SKIP_AUTHOR
      ldb   gd3TagReleaseDate,U 
      beq   GD3_SKIP_DATE
      leax  gd3TagDateLabel,PCR 
      lbsr  PRINT_STR_OS9
      leax  gd3TagReleaseDate,U 
      lbsr  PRINT_STR_OS9
GD3_SKIP_DATE
      ldb   gd3TagMadeByName,U 
      beq   GD3_SKIP_MADE_BY
      leax  gd3TagMadeByLabel,PCR 
      lbsr  PRINT_STR_OS9
      leax  gd3TagMadeByName,U 
      lbsr  PRINT_STR_OS9
GD3_SKIP_MADE_BY
      ldb   gd3TagNotes,U 
      beq   GD3_SKIP_NOTES
      leax  gd3TagNotesLabel,PCR 
      lbsr  PRINT_STR_OS9
      leax  gd3TagNotes,U 
      lbsr  PRINT_STR_OS9
GD3_SKIP_NOTES

GD3_PRINT_TAG_EXIT
      puls  D,X,U,PC


; ------------------------------------------------------------------
; calculate song length from total samples
; Entry: X = pointer to 32 bit total number of samples in song track
; ------------------------------------------------------------------
CALCULATE_SONG_LENGTH
      pshs  U,Y,X,D 

      ldu   <uRegImage

      ldd   ,X 
      std   <u32Value
      ldd   2,X 
      std   <u32Value+2

      ldd   #0
      ;std   <u16Value
      clra 
      sta   vgmSongLengthMins,U
      sta   vgmSongLengthSecs,U

      leax  u32Value,U 
      leay  vgmSamplesPerSec,PCR 
CALCULATE_SONG_LENGTH_DIV
      lbsr  SUBTRACT_32BIT
      bcs   CALCULATE_SONG_LENGTH_DIV_DONE
      addd  #1
      bra   CALCULATE_SONG_LENGTH_DIV

CALCULATE_SONG_LENGTH_DIV_DONE
      ; now we have length in seconds. store result temporarily
      lbsr  ADD_32BIT         ; get remainder back for fractional seconds 
      ldy   2,X               ; load only relevant 16 bit remainder of u32Value 
      cmpy  #22050            ; if we have half or more samples/sec left, add extra second to round 
      blo   CALCULATE_SONG_LENGTH_MINUTE_DIV    ; skip if less 
      addd  #1                ; add an extra second to round 
CALCULATE_SONG_LENGTH_MINUTE_DIV
      subd  #60         ; 60 secs per minute 
      bcs   CALCULATE_SONG_LENGTH_MINUTE_DIV_DONE
      inc   vgmSongLengthMins,U 
      bra   CALCULATE_SONG_LENGTH_MINUTE_DIV

CALCULATE_SONG_LENGTH_MINUTE_DIV_DONE
      addd  #60         ; get remainder back 
      stb   vgmSongLengthSecs,U 

      puls  D,X,Y,U,PC 

; -----------------------------------------------------------------------------------
; User state. X points at vgmLoopOffset, the checked music offset.
; Divide by 8192 in place. Return the block index in the high word
; and byte offset in the low word. D,Y scratch. Preserve X,U.
; Carry set if the index would use the map's terminator.
VGM_CALC_BLOCK_FROM_OFFSET
      leay  vgmBlockSizeConst,PCR
      clrb
VGM_CALC_BLOCK_FROM_OFFSET_DIVIDE
      lbsr  SUBTRACT_32BIT
      bcs   VGM_CALC_BLOCK_FROM_OFFSET_FOUND
      incb
      cmpb  #255
      blo   VGM_CALC_BLOCK_FROM_OFFSET_DIVIDE
      orcc  #1
      rts
VGM_CALC_BLOCK_FROM_OFFSET_FOUND
      lbsr  ADD_32BIT         ; undo the last subtraction
      clra                    ; zero-extend the index and clear carry
      std   ,X
      rts

; --------------------------------------------------------------------
; copy in the appropriate vgm soundchip clock speed to vgmCurrentClock
; Entry: X = pointer to appropriate offset in VGM header for clock
; 	  	 speed to copy
; --------------------------------------------------------------------
GRAB_VGM_CLOCK_VALUE
	pshs 	D 

	lda  	3,X 
	ldb  	2,X 
	std  	<vgmCurrentClock 
	lda  	1,X 
	ldb  	,X 
	std  	<vgmCurrentClock+2

	puls 	D,PC 

; --------------------------------------------------------------------
; User state. A = zero-based MPI slot (0..3), U = process data.
; Processes share the module, including its strings.
; Copy the template into our own stringBuffer before replacing '?'.
; PRINT_STR_OS9 finishes with the copy before PRINT_VGM_CLOCK reuses it.
; STRING_COPY_RAW preserves A. U preserved, D/X/Y and flags scratch.
CCT_PrintSlot
      leax  strOutputSlot,PCR
      leay  stringBuffer,U
      lbsr  STRING_COPY_RAW
      leax  stringBuffer,U
      adda  #'1'              ; show slots 1 through 4
      sta   strSlotDigit-strOutputSlot,X
      lbra  PRINT_STR_OS9

; --------------------------------------------------------------------
PRINT_VGM_CLOCK
	pshs 	U,Y,X 

	ldu 	<uRegImage
	; convert VGM clock speed into ascii and print it
	leay 	stringBuffer,U 
	leax 	strVGMclock,PCR 
	lbsr 	STRING_COPY_RAW
	leax 	vgmCurrentClock,U 
	lbsr 	CONVERT_BINARY32_DECIMAL
	lbsr 	STRING_COPY_RAW
	leax  strHz,PCR 
	lbsr 	STRING_COPY_RAW
	leax 	stringBuffer,U 
	lbsr 	PRINT_STR_OS9

	puls 	X,Y,U,PC 

      include cctlifetime.inc
PAUSE_5_CYCLES
*************************************************************************************
	EMOD 
MODULE_SIZE 	; put this at the end so it can be used for module size 


