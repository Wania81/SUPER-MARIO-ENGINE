# Super Mario Engine – COAL Semester Project

This is our COAL semester project. We made a simple Super Mario game using 8086 Assembly Language (NASM). It runs in DOSBox and uses VGA Mode 13h for graphics.

## Team Members

| Name | Roll Number | Class | Modules |
|---|---|---|---|
| Wania Hassan | 25F0018 | BSAI-3B | Modules 1–6 and 14 |
| Seemal Atif | 25F0115 | BSAI-3B | Modules 7–13 and 15 |

## How to Build and Run

1. Open the project folder.
2. Run `build.bat` to build the game, or use:

   `nasm -f bin mario.asm -o MARIO.COM`

3. Open DOSBox and run these commands:

   `mount c .`

   `c:`

   `MARIO.COM`

## Game Controls

- Left / Right Arrow: Move Mario
- Left Shift: Run
- Space: Jump
- P: Pause the game
- Esc: Return to title screen or exit
- Up / Down: Select menu options
- Enter: Select an option

**Debug keys:**
- F1: Add 5 seconds to the timer
- F2: Set coins to 99

## Memory and Graphics

The game uses VGA Mode 13h with a resolution of 320 × 200 pixels. A separate 64,000-byte memory area is used as a frame buffer. The game draws the screen there and then copies it to video memory.

## Game States

The game includes a title screen, playing state, pause screen, life lost, game over and level complete screens. The player can also restart or exit the game.

## Known Limitations

Some features are still limited. The castle is not fully drawn, and the heart symbol uses a ROM font character. No extra bonus features have been added.