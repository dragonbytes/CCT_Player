# How cctplay keeps time while OS-9 works

Todd Wallace’s decoders still read the music. The OS-9 clock now delivers
register writes while Shell, GShell or a disk driver uses the CPU.

```text
Before   decoder → write chip → count CPU cycles with interrupts masked
Now      decoder → add sample waits → queue writes with deadlines
                                            ↓
         OS-9 Clock → CCTOut IRQ → select slot → write chip → restore slot
```

## Build and run

Use LWASM 4.22 and ToolShed on the host.

```sh
sh build.sh
os9 ident build/cctplay build/cctsound
```

Copy **`build/cctplay` and `build/cctsound`** to `/h1` in binary mode with execute permission.
The repository’s root `cctplay` is the original. Cold boot stock Level II EOU
to clear older modules. In a foreground CoWin Shell, run

```text
width 80
ident -s /h1/cctplay
ident -s /h1/cctsound
chx /h1
cctplay
```

- Check the player and **CCTOut** CRCs against the build. The first row of
  `cctsound` identifies only its loader.
- Look for **Toggle Browse** and **Q then S / F / B** in the help.
  `cctplay -i` lists formats and hardware. Neither command opens sound.
- `chx` changes where Shell finds programs. The data directory stays put.
  `cctplay` loads its companion automatically. Leave OS9Boot and Startup alone.
- Try the [Mega Mini](#try-the-mega-mini) or [CoCoPSG](#try-a-command-split-across-two-blocks)
  example below. A PSG song needs a PSG even when the player detects OPL.
  After testing, use `chx /dd/cmds` to restore the standard execution directory.

## Follow one command during playback

1. [VGM_YM2149_WAIT_SAMPLES](cct_os9.asm#L1801) calls [CCT_WAIT_SAMPLES](cct_os9.asm#L2034). At 44,100 samples/s,
   400 + 335 samples make one nominal 60 Hz tick. The NTSC player uses
   736 samples per tick. Writes due after 400 and 735 samples both fall on
   tick 1, in order. One more sample completes that tick. Round only the
   deadline. Rounding each wait would take two ticks.
2. [CCT_MAP_SONG](cct_os9.asm#L1972) maps one 8 KiB block through OS-9 so the mapping survives
   a task switch. [VGM_YM2149_CMD_CHIP](cct_os9.asm#L1769) reads the register into A.
   If the value falls in the next block, [VGM_GET_RAM_BLOCK](cct_os9.asm#L1970) preserves A.
3. For `A0 07 3E` after 400 samples, [CCT_WRITE_PSG](cct_os9.asm#L2165) passes the register
   and value to [CCT_QUEUE](cct_os9.asm#L2172). [CCT_PUT](cct_os9.asm#L2206) stores `00 01 83 07 3E`.
   The [record](cct.d) holds tick 1, the PSG operation, register and value.
4. [Borrow](cctsound.asm#L400) lends the decoder a block. The decoder unmaps it before [Publish](cctsound.asm#L428)
   makes it visible to the clock. Playback starts at a full queue, the end
   marker or an [early start](PLAYBACK.md#queue-and-clock).
5. [IRQ](cctsound.asm#L489) takes up to 22 records per pass. [WriteChip](cctsound.asm#L757) selects the slot,
   [WritePSG](cctsound.asm#L787) sends `$07` to `$FF5E` and `$3E` to `$FF5F`, then the driver restores
   the live slot. Late records stay in order with their original deadlines.

## Controls

| Key | Result |
|---|---|
| **B** | Browse the song’s folder or return to playback. |
| **Up / Down**, **Enter** | Move one row, then open a folder, song or list. Select `[..]` for the parent. |
| **Shift + Up / Down**, **Shift + Left / Right** | Page up/down or jump to the first/last entry. |
| **Left / Right** | Tap for previous/next. Hold to seek in five-second steps. |
| **Space** | Pause or resume. Long songs can take time to reconstruct. |
| **Q** then **B / S / F** | Go back, stop and wait for cleanup, or return to Shell while this track finishes. |
| **BREAK** | Cancel foreground playback. |

A direct file plays alone. An M3U follows its list. Choosing a song in Browse
continues through that folder. Launch with `&` to leave the keyboard to Shell.
See [ownership and cleanup](PLAYBACK.md#ownership-and-cleanup) for forced exits.

[PARAMS_CHECK_FOR_LOOP](cct_os9.asm#L526) accepts `-l 0` for one pass, `-l 1` through `-l 9`
for extra passes (default one), or `-l F` for endless play. A VGM without
a loop plays once. Try `-l 10` with a filename. Expect “Invalid parameter”.

## Try the Mega Mini

Run this Python 3 example after building. It creates an eight-second OPL3
loop with a higher note on each downbeat.

```python
from pathlib import Path
from struct import pack, pack_into

# Enable OPL3 and set up one two-operator voice on both outputs.
setup = bytes.fromhex("5F0501 5EBD00 5E2001 5E2321 5E403F 5E4314 "
                      "5E60F2 5E63F2 5E8077 5E830F 5EC030 5EA098")
notes = bytearray()
for second in range(8):
    for pitch in (0x35, 0x31, 0x31, 0x31):
        # Each beat lasts 11,025 samples. Release after the first third.
        notes += pack("<BBBBH", 0x5E, 0xB0, pitch, 0x61, 3675)
        notes += pack("<BBBBH", 0x5E, 0xB0, pitch & ~0x20, 0x61, 7350)

header = bytearray(128)
music = setup + notes + b"\x66"
samples = 8 * 44100
loop = len(header) + len(setup)
pack_into("<4sII", header, 0, b"Vgm ", len(header) + len(music) - 4, 0x151)
pack_into("<III", header, 0x18, samples, loop - 0x1C, samples)
pack_into("<I", header, 0x34, len(header) - 0x34)
pack_into("<I", header, 0x5C, 14318180)
Path("build/beat.vgm").write_bytes(header + music)
```

Copy `build/beat.vgm` to `/h1` in binary mode.

- Run `cctplay -l 0 /h1/beat.vgm`. Expect 32 notes, silence and the prompt.
- Run `cctplay -l F /h1/beat.vgm`. Toggle **B** twice. Listen for uneven beats.
- In Browse, hold **Right** for two seconds. Release and tap **Down**.
  The highlight should move once. Repeat with **Q**. Expect a prompt response.
- Early in a pass, press **Q** then **F**. Run `dir /h1` while the pass finishes.
  Restart and press **Q** then **S**. Expect silence before the prompt.

## Try a command split across two blocks

This Python 3 example targets a CoCoPSG in slot 2. In `split.vgm`, 8,190
one-sample waits put the mixer register at the end of one block and its
value at the start of the next.

```python
from pathlib import Path
from struct import pack_into

data = b"\x70" * 8190
data += bytes.fromhex("A0 07 3E A0 00 C8 A0 01 00 A0 08 0C 61 22 56")
data += bytes.fromhex("A0 00 FA 61 22 56 A0 08 00 66")
header = bytearray(128)
pack_into("<4sII", header, 0, b"Vgm ", 124 + len(data), 0x151)
pack_into("<I", header, 0x18, 8190 + 44100)
pack_into("<I", header, 0x34, 128 - 0x34)
pack_into("<IB", header, 0x74, 2000000, 0x10)
Path("build/split.vgm").write_bytes(header + data)

# Repeat the two notes eight times per pass. Skip the initial waits
# and put a single end command after the last pair.
music = data[8190:-1] * 8 + b"\x66"
samples = 8 * 44100
pack_into("<I", header, 0x04, len(header) + len(music) - 4)
pack_into("<III", header, 0x18, samples, len(header) - 0x1C, samples)
Path("build/loop.vgm").write_bytes(header + music)

# Set up the first note once. Repeat just a one-sample wait.
tone = music[:12]
rest = tone + bytes.fromhex("61 01 00 66")
pack_into("<I", header, 4, len(header) + len(rest) - 4)
pack_into("<III", header, 0x18, 1, len(header) + len(tone) - 0x1C, 1)
Path("build/rest.vgm").write_bytes(header + rest)

# Move $61 from offset 8188 to 8191 without changing the time.
# One $73 and four $70 commands both wait four samples.
for name, lead in (("same", b"\x73" + b"\x70"*8175), ("edge", b"\x70"*8179)):
    music = tone + lead + rest[12:]
    pack_into("<I", header, 4, len(header) + len(music) - 4)
    loop = len(header) + len(tone) + len(lead)
    pack_into("<III", header, 0x18, 8180, loop - 0x1C, 1)
    Path(f"build/{name}.vgm").write_bytes(header + music)

# Hold the same note across a one-tick repeat. Only writer.vgm
# repeats a register write, so its decoder must read every pass.
for name, wait, tail in (("near", 735, "66"), ("tick", 736, "66"),
                         ("writer", 736, "A0 00 C8 66")):
    intro = tone + b"\x70"*8179
    music = intro + bytes([0x61]) + wait.to_bytes(2, "little") + bytes.fromhex(tail)
    pack_into("<I", header, 4, len(header) + len(music) - 4)
    loop = len(header) + len(intro)
    pack_into("<III", header, 0x18, 8179 + wait, loop - 0x1C, wait)
    Path(f"build/{name}.vgm").write_bytes(header + music)
```

Copy the eight files to `/h1` in binary mode. Run `cctplay /h1/split.vgm`
twice. Listen for a high note, a lower note and silence each time.
HD6309 MAME produced these register/value pairs on both runs.

```text
07 3E    00 C8    01 00    08 0C    first note
00 FA                               half a second later
08 00    07 3F                      volume off, then driver mute
```

### Check loops and cancellation

Run `cctplay -l 2 /h1/loop.vgm`. Expect three eight-second passes. Pause in
pass two and press **Q** then **F**. The worker should finish all 24 seconds
of music. For the checks below, use `cctplay -l F /h1/loop.vgm`, substituting
each filename in turn.

| File | Check |
|---|---|
| `loop.vgm` | **Q F** two seconds in should end at eight seconds. Repeat during pass two for sixteen. |
| `split.vgm` | With no loop point, both notes play once. |
| `rest.vgm` | Pause after five seconds, then **Q F**. Replay `split.vgm` immediately. Expect no busy error. |
| `same.vgm`, `edge.vgm` | Pause, resume, then **Q S** during refill. Repeat with **Q F**. Only `edge` splits the wait across blocks. |
| `near.vgm`, `tick.vgm` | Repeat the pause test with 735- and 736-sample rests. Both should respond promptly. |
| `writer.vgm` | During refill try **B**, then **BREAK**. Repeat with **Space**, then **BREAK**. Try **Q B Q S** in quick succession. |

Also press **BREAK** at startup and during **Q F** before the prompt returns.
Check for silence and a clean first `dir /h1` after each cancellation.
After the prompt returns, BREAK belongs to Shell.
