<img width="1048" height="128" alt="loho" src="https://github.com/user-attachments/assets/f4e64d14-27b4-4922-97ef-acf454a63e4c" />

# WL8 (WeLove8bit)

An 8-bit console emulator written in Lua (LuaJIT) with **LÖVE 11.5**.

## Features

- **CPU:** Ricoh 2A03 (6502).
- **PPU:** NTSC (60 Hz, 262 scanlines) and PAL (50 Hz, 312 scanlines) with auto-detection, scrolling, 8×8 / 8×16 sprites, Sprite 0 Hit, and Color Emphasis.
- **APU:** 5-channel audio (Pulse 1 & 2, Triangle, Noise, DMC) with non-linear mixing.
- **Mappers:** `0` (NROM), `1` (MMC1), `2` (UxROM), `3` (CNROM), `4` (MMC3 + scanline IRQ), `7` (AxROM), `66` (GxROM).
- **Graphics & Shaders:**
  - **xBR Upscaler:** `2X`, `3X`, `4X`, `FULL`
  - **Shaders:** `CRT`, `Scanlines`, `Grid`, `Mono` (works together with xBR)
  - **Display:** `Nearest` / `Linear`, `Fit` / `4:3` / `Integer` / `Stretch`, `Overscan`, `Brightness` & `Contrast`
- **Input:** Keyboard + 2-player Gamepad support (SDL & generic USB), Last-Input Wins SOCD, input latching, Turbo buttons, and key rebinding.
- **Saves:** 5 Save State slots (zlib-compressed) + automatic battery SRAM (`.sav`).
- **UI & Tools:** 4-color 8-bit UI, JIT warmup on ROM load, and a performance HUD.

## Download

Pre-built Windows executable (no LÖVE installation required):
**[Download WL8 on itch.io](https://miomi3777.itch.io/wl8)**

## How to Run from Source

1. Install [LÖVE 11.5](https://love2d.org/).
2. Run the project folder:
   ```bash
   love .
   ```
   Or pass a ROM path directly:
   ```bash
   love . path/to/homebrew.nes
   ```
3. Drag & drop any `.nes` file into the window, or open the **ROM** tab → **OPEN FOLDER ROMS** and put your `.nes` files there.

## Hotkeys

| Key | Action |
| :--- | :--- |
| `F5` / `F9` / `F6` | Save State / Load State / Switch Slot (`1–5`) *(rebindable)* |
| `F11` / `Alt + Enter` | Toggle Fullscreen |
| `Tab` | Switch Region (`NTSC 60Hz` / `PAL 50Hz`) |
| `P` | Pause / Resume |
| `R` | Reset |
| `M` / `-` / `+` | Mute / Volume Down / Volume Up |
| `F1` | Toggle Top Bar |
| `F2` | Open Controls |
| `F3` | Toggle Performance HUD |
| `F4` | Copy Performance Report to Clipboard (`perf.log`) |

## Project Structure

```text
WL8/
├── conf.lua
├── main.lua
└── src/
    ├── nes.lua          # Main console wrapper
    ├── cartridge.lua    # iNES / NES 2.0 ROM loader
    ├── mappers.lua      # Mappers 0, 1, 2, 3, 4, 7, 66
    ├── bus.lua          # Memory bus & I/O
    ├── cpu.lua          # 6502 (2A03) CPU
    ├── ppu.lua          # 2C02 / 2C07 PPU
    ├── apu.lua          # 5-channel APU
    ├── graphics.lua     # GLSL shaders, xBR, scaling
    ├── input.lua        # Keyboard input
    ├── gamepad.lua      # P1 & P2 gamepad input
    ├── saves.lua        # Save States & SRAM (.sav)
    ├── warmup.lua       # LuaJIT warmup loader
    ├── logger.lua       # Performance HUD & logger
    └── UI/
        ├── ui.lua       # UI
        ├── icon.png     # Window icon
        ├── wl8.png      # 8x8 logo
        └── font/
            ├── PressStart2P-Regular.ttf
            └── OFL.txt
```

## Credits

- Font: **Press Start 2P** (SIL Open Font License)
- Made with [LÖVE 2D](https://love2d.org/)

## Disclaimer

WL8 is an independent, clean-room open-source emulator created for educational and homebrew purposes. It is not affiliated with, endorsed by, or associated with Nintendo. **No copyrighted ROMs or BIOS files are included.**

## License

MIT License
